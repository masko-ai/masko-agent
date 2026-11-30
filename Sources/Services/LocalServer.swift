import Foundation
import Network

@Observable
final class LocalServer {
    enum LifecycleState: String {
        case stopped
        case starting
        case running
        case retryWaiting = "retry_waiting"
        case failed
    }

    private var listener: NWListener?
    private var runtimePortFileTimer: Timer?
    private(set) var lifecycleState: LifecycleState = .stopped
    var isRunning: Bool { lifecycleState == .running }
    private(set) var port: UInt16 = Constants.serverPort

    var onEventReceived: ((AgentEvent) -> Void)?
    var onPermissionRequest: ((AgentEvent, NWConnection) -> Void)?
    /// DEBUG-only dev mascot install endpoint:
    /// `POST /dev/mascots/install { slug?, activate?, config }`
    var onDevMascotInstallReceived: ((DevMascotInstallRequest) -> Void)?
    /// DEBUG-only dev mascot removal endpoint:
    /// `POST /dev/mascots/remove { slug?, name? }`
    var onDevMascotRemoveReceived: ((DevMascotRemoveRequest) -> Void)?
    /// Authenticated local diagnostic endpoint:
    /// `POST /v1/debug/connection-doctor/report`
    var onConnectionDoctorReportRequested: ((@escaping (ConnectionDoctorReportResponse) -> Void) -> Void)?
    /// Authenticated read-only live snapshot: `GET /v1/debug/sessions`.
    var onSessionsSnapshotRequested: ((@escaping (SessionsSnapshotResponse) -> Void) -> Void)?
    #if DEBUG
    /// Authenticated read-only snapshot used by terminal verification.
    var onDebugDesktopStateRequested: (() -> DebugDesktopStateResponse)?
    /// Authenticated development control for exercising the same
    /// surface-command paths used by the UI and global event tap.
    var onDebugSurfaceCommandRequested: ((MaskoSurfaceCommand) -> Bool)?
    /// Authenticated development control for resolving a live interaction.
    var onDebugInteractionResponseRequested: ((DebugInteractionResponseRequest) -> Bool)?
    /// Authenticated development input injection at the EventBus boundary.
    /// This exercises normal app subscriptions without modifying observers or
    /// adding app-specific test controls.
    var onDebugRawInputRequested: ((String, ConditionValue) -> Void)?
    #endif
    /// Authenticated Hermes event ingestion: `POST /v1/hermes/events`.
    var onHermesEventReceived: ((HermesEventRequest) -> Void)?
    /// Authenticated blocking Hermes question bridge:
    /// `POST /v1/hermes/interactions`.
    var onHermesInteractionReceived: ((HermesInteractionRequest, NWConnection) -> Void)?
    /// Authenticated OpenCode event ingestion: `POST /v1/opencode/events`.
    var onOpenCodeEventReceived: ((OpenCodeEventRequest) -> Void)?
    /// Authenticated blocking OpenCode question and permission bridge:
    /// `POST /v1/opencode/interactions`.
    var onOpenCodeInteractionReceived: ((OpenCodeInteractionRequest, NWConnection) -> Void)?
    /// Authenticated local Masko MCP: `POST /mcp`, one JSON-RPC message per
    /// request (see ``MaskoMCPRouter``). The second argument is the agent's
    /// name from the `Masko-Agent-Client` header the bridge sends.
    @ObservationIgnored var onMCPRequest: (@MainActor (Data, String?) async -> MaskoMCPHTTPReply)?

    private var retryCount = 0
    private static let maxRetries = 3
    /// Max ports to try before giving up (49152..49161)
    private static let maxPortAttempts: UInt16 = 10

    func start() throws {
        switch lifecycleState {
        case .starting, .running, .retryWaiting:
            if lifecycleState == .running {
                ensureRuntimePortFile()
            }
            return
        case .stopped, .failed:
            break
        }

        lifecycleState = .starting
        do {
            try startCurrentPortListener()
        } catch {
            lifecycleState = .failed
            throw error
        }
    }

    private func startCurrentPortListener() throws {
        precondition(listener == nil, "LocalServer must not replace a live or starting listener")

        let params = NWParameters.tcp
        // Enable SO_REUSEADDR so we can rebind immediately after a crash/restart
        // (avoids TIME_WAIT blocking the port for up to 60s)
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        // Bind to loopback only, so the listener is never reachable from
        // the LAN (GET /health is open). Without this required endpoint,
        // NWListener binds every interface. Web pages on this Mac can still
        // reach loopback, which is why every write route needs the token
        // and browser requests are refused (LocalHTTPRequestOriginPolicy).
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
        let newListener = try NWListener(using: params)
        listener = newListener

        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }

        newListener.stateUpdateHandler = { [weak self, weak newListener] state in
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.listener === newListener else { return }
                switch state {
                case .ready:
                    self.lifecycleState = .running
                    self.retryCount = 0
                    // If we landed on a different port than default, persist it.
                    // hook-sender reads the port file at runtime, so changing
                    // ports must not change any per-agent hook registration.
                    if self.port != Constants.serverPort {
                        Constants.setServerPort(self.port)
                    }
                    self.startRuntimePortFileMaintenance()
                    print("[masko-agent] Server listening on port \(self.port)")
                case .failed(let error):
                    self.lifecycleState = .starting
                    self.stopRuntimePortFileMaintenance(removeOwnedFile: true)
                    self.listener?.cancel()
                    self.listener = nil
                    self.tryNextPort(reason: "failed", error: error)
                case .waiting(let error):
                    // .waiting means the port is unavailable (e.g. held by rapportd
                    // or in TIME_WAIT after a crash). Try the next port.
                    self.lifecycleState = .starting
                    self.stopRuntimePortFileMaintenance(removeOwnedFile: true)
                    self.listener?.cancel()
                    self.listener = nil
                    self.tryNextPort(reason: "waiting", error: error)
                case .cancelled:
                    self.lifecycleState = .stopped
                    self.stopRuntimePortFileMaintenance(removeOwnedFile: true)
                default:
                    break
                }
            }
        }

        newListener.start(queue: .global(qos: .userInitiated))
    }

    /// Try the next port in the range. If all ports exhausted, retry with backoff.
    private func tryNextPort(reason: String, error: Error) {
        guard lifecycleState != .stopped else { return }
        let nextPort = port + 1
        if nextPort < Constants.defaultServerPort + Self.maxPortAttempts {
            print("[masko-agent] Port \(port) \(reason): \(error) - trying \(nextPort)...")
            port = nextPort
            lifecycleState = .starting
            do {
                try startCurrentPortListener()
            } catch {
                tryNextPort(reason: "creation failed", error: error)
            }
        } else {
            // All ports exhausted, retry from default with backoff
            guard retryCount < Self.maxRetries else {
                lifecycleState = .failed
                print("[masko-agent] Server gave up after trying ports \(Constants.defaultServerPort)-\(port) x\(Self.maxRetries)")
                return
            }
            retryCount += 1
            port = Constants.defaultServerPort
            let delay = min(Double(2 << retryCount), 30.0)
            lifecycleState = .retryWaiting
            print("[masko-agent] All ports busy - retry \(retryCount)/\(Self.maxRetries) in \(Int(delay))s...")
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.lifecycleState == .retryWaiting else { return }
                self.lifecycleState = .starting
                do {
                    try self.startCurrentPortListener()
                } catch {
                    self.tryNextPort(reason: "creation failed", error: error)
                }
            }
        }
    }

    /// How often a deleted or overwritten port file is put back, overridable
    /// by tests.
    @ObservationIgnored var runtimePortFileCheckInterval: TimeInterval = 1

    /// Read limits, overridable by tests.
    @ObservationIgnored var framingLimits = LocalHTTPRequestFramer.Limits.standard
    /// A request must arrive in full within this time. Connections are not
    /// touched after the request is read: permission, Hermes and OpenCode
    /// interactions hold them open on purpose until the person answers.
    @ObservationIgnored var readDeadline: TimeInterval = 10
    /// Connections still sending their request. Above this, new ones are
    /// refused so slow senders cannot exhaust memory or file descriptors.
    @ObservationIgnored var maxReadingConnections = 64

    @ObservationIgnored private let readingLock = NSLock()
    @ObservationIgnored private var readingConnections = 0

    private func reserveReadingSlot() -> Bool {
        readingLock.lock()
        defer { readingLock.unlock() }
        guard readingConnections < maxReadingConnections else { return false }
        readingConnections += 1
        return true
    }

    private func releaseReadingSlot() {
        readingLock.lock()
        readingConnections -= 1
        readingLock.unlock()
    }

    /// Performance: one framing pass per received chunk (header scan plus a
    /// small header parse), one timer per connection while it is read.
    private func handleConnection(_ connection: NWConnection) {
        guard reserveReadingSlot() else {
            connection.cancel()
            return
        }
        let pending = PendingRequest()
        connection.start(queue: .global(qos: .userInitiated))

        let deadline = DispatchWorkItem { [weak self] in
            guard pending.settle() else { return }
            self?.releaseReadingSlot()
            connection.cancel()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + readDeadline,
            execute: deadline
        )

        func finish(_ action: () -> Void) {
            guard pending.settle() else { return }
            deadline.cancel()
            releaseReadingSlot()
            action()
        }

        // Only one receive is outstanding at a time, so `pending.data` is
        // never touched concurrently.
        func readMore() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self else {
                    finish { connection.cancel() }
                    return
                }
                if let data {
                    pending.data.append(data)
                }

                // Process as soon as a complete request (headers plus the
                // Content-Length body) is in. curl keeps the connection open
                // waiting for the answer (PermissionRequest uses
                // --max-time 120), so waiting for the close would deadlock.
                switch LocalHTTPRequestFramer.frame(pending.data, limits: self.framingLimits) {
                case .complete(let request):
                    finish { self.processRequest(request, connection: connection) }
                case .reject(let status, let reason):
                    finish { self.sendResponse(connection: connection, status: status, body: reason) }
                case .needMore:
                    if isComplete || error != nil {
                        finish { connection.cancel() }
                    } else {
                        readMore()
                    }
                }
            }
        }

        readMore()
    }

    private final class PendingRequest {
        var data = Data()
        private let lock = NSLock()
        private var settled = false

        /// True exactly once: for the first of "request read", "rejected",
        /// "closed" and "deadline passed".
        func settle() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !settled else { return false }
            settled = true
            return true
        }
    }

    private func processRequest(_ request: LocalHTTPRequest, connection: NWConnection) {
        if case .reject(let status, let reason) = LocalHTTPRequestOriginPolicy.evaluate(request) {
            sendResponse(connection: connection, status: status, body: reason)
            return
        }

        // Route: GET /health, the open liveness check hook-sender runs
        // before posting.
        if request.method == "GET", request.path == "/health" {
            sendResponse(connection: connection, status: "200 OK", body: "ok")
            return
        }

        // Route: /mcp, the local Masko MCP the stdio bridge forwards to.
        if Self.isMCPPath(request.path) {
            handleMCPRequest(request, connection: connection)
            return
        }

        let bodyData = request.body

        // DEBUG-only traffic log: every inbound POST body, before routing.
        // Release builds compile this to a no-op via TrafficCapture.isEnabled.
        TrafficCapture.logInbound(route: request.path, body: bodyData)

        // Route: /v1/* (token-auth'd). Returns true if matched.
        if handleHTTPAPIRouteIfMatching(
            firstLine: request.requestLine,
            httpString: request.headerBlock,
            bodyData: bodyData,
            connection: connection
        ) {
            return
        }

        // Route: POST /hook, agent hook events from hook-sender.
        if request.method == "POST", request.path == "/hook" {
            guard authorized(request, connection: connection) else { return }

            // Grok also loads the user's Claude-compatible hooks. Those hooks
            // receive Grok's camelCase payload in addition to the dedicated
            // Grok hook installed by Masko, so accepting them would duplicate
            // every lifecycle event. The dedicated hook normalizes the payload
            // to hook_event_name and tags it as grok-build before forwarding.
            if Self.isDuplicateGrokCompatibilityHook(bodyData) {
                sendResponse(connection: connection, status: "200 OK", body: "OK")
                return
            }

            let decoder = JSONDecoder()
            do {
                let event = try decoder.decode(AgentEvent.self, from: bodyData)
                DispatchQueue.main.async {
                    HookDiagnostics.shared.record(.init(
                        receivedAt: event.receivedAt,
                        stage: "local_server_decode",
                        hookEventName: event.hookEventName,
                        source: event.source,
                        assistantClientKind: "\(event.assistantClientKind)",
                        sessionId: event.sessionId,
                        route: "/hook",
                        connectorId: nil,
                        status: "decoded",
                        detail: nil
                    ))
                }

                // PermissionRequest: hold connection open for user decision.
                // Only the onPermissionRequest path fires. The owning
                // connector/app emits the passive event and active interaction
                // together so session memory and UI state stay correlated.
                if event.eventType == .permissionRequest, let handler = onPermissionRequest {
                    DispatchQueue.main.async {
                        handler(event, connection)
                    }
                    return
                }

                DispatchQueue.main.async { [weak self] in
                    self?.onEventReceived?(event)
                }
            } catch {
                let diagnostic = Self.hookDecodeDiagnostic(bodyData: bodyData, error: error)
                print("[masko-agent] Hook received but failed to decode JSON: \(diagnostic.detail)")
                DispatchQueue.main.async {
                    HookDiagnostics.shared.record(.init(
                        receivedAt: Date(),
                        stage: "local_server_decode",
                        hookEventName: diagnostic.hookEventName,
                        source: diagnostic.source,
                        assistantClientKind: diagnostic.source,
                        sessionId: nil,
                        route: "/hook",
                        connectorId: nil,
                        status: "decode_failed",
                        detail: diagnostic.detail
                    ))
                }
            }
            sendResponse(connection: connection, status: "200 OK", body: "OK")
            return
        }

        // Legacy `POST /input` was removed 2026-04-19. Mascot control is
        // app-owned and is not exposed as a direct connector route.

        #if DEBUG
        // Route: POST /dev/mascots/install, local dev install from a v1
        // canvas export. Called by the dev scripts with curl; browsers are
        // refused by the origin policy above.
        if request.method == "POST", request.path == "/dev/mascots/install" {
            guard authorized(request, connection: connection),
                  let devRequest = decodeOrReject(
                      DevMascotInstallRequest.self,
                      from: bodyData,
                      connection: connection,
                      invalidBody: { error in
                          print("[masko-agent] Dev mascot install decode failed: \(error)")
                          return "Invalid dev install JSON: \(error)"
                      }
                  ) else { return }
            print("[masko-agent] Dev mascot install received: \(devRequest.config.name)")
            DispatchQueue.main.async { [weak self] in
                self?.onDevMascotInstallReceived?(devRequest)
            }
            sendResponse(connection: connection, status: "200 OK", body: "OK")
            return
        }

        // Route: POST /dev/mascots/remove, local dev cleanup by slug/name or
        // all dev installs.
        if request.method == "POST", request.path == "/dev/mascots/remove" {
            guard authorized(request, connection: connection),
                  let devRequest = decodeOrReject(
                      DevMascotRemoveRequest.self,
                      from: bodyData,
                      connection: connection,
                      invalidBody: { _ in "Invalid dev remove JSON" }
                  ) else { return }
            DispatchQueue.main.async { [weak self] in
                self?.onDevMascotRemoveReceived?(devRequest)
            }
            sendResponse(connection: connection, status: "200 OK", body: "OK")
            return
        }
        #endif

        sendResponse(connection: connection, status: "404 Not Found", body: "Not Found")
    }

    static func isMCPPath(_ path: String) -> Bool {
        path == "/mcp" || path.hasPrefix("/mcp?")
    }

    /// `POST /mcp`. The connection stays open while a tool runs (`ask`
    /// waits for the person); when the bridge goes away first, the tool
    /// call is cancelled so its question card goes away too.
    private func handleMCPRequest(_ request: LocalHTTPRequest, connection: NWConnection) {
        guard request.method == "POST" else {
            // No server-sent event stream: every answer comes in the POST reply.
            sendResponse(connection: connection, status: "405 Method Not Allowed", body: "Use POST")
            return
        }
        guard authorized(request, connection: connection) else { return }
        guard let handler = onMCPRequest else {
            sendResponse(connection: connection, status: "503 Service Unavailable", body: "Masko MCP is not ready")
            return
        }
        let body = request.body
        let clientName = request.header("masko-agent-client")
            .map { String($0.prefix(64)) }
        let held = HeldHTTPConnection(connection: connection)
        let task = Task { @MainActor in
            let reply = await handler(body, clientName)
            guard !Task.isCancelled else { return }
            switch reply {
            case .json(let data):
                held.send(body: data)
            case .accepted:
                held.send(status: "202 Accepted", contentType: nil, body: Data())
            }
        }
        held.monitorClose { task.cancel() }
    }

    /// Checks the bearer token and answers 401 when it is missing or wrong.
    /// 401, never 403: hook-sender reads 403 as a "deny" answer.
    private func authorized(_ request: LocalHTTPRequest, connection: NWConnection) -> Bool {
        guard HTTPToken.validate(authorizationHeader: request.header("authorization")) else {
            sendResponse(connection: connection, status: "401 Unauthorized", body: "Missing or invalid bearer token")
            return false
        }
        return true
    }

    #if DEBUG
    /// Decodes a dev route body, or answers 400 with the route's own message.
    private func decodeOrReject<Body: Decodable>(
        _ type: Body.Type,
        from data: Data,
        connection: NWConnection,
        invalidBody: (Error) -> String
    ) -> Body? {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            sendResponse(connection: connection, status: "400 Bad Request", body: invalidBody(error))
            return nil
        }
    }
    #endif

    private struct HookDecodeDiagnostic {
        let source: String?
        let hookEventName: String?
        let detail: String
    }

    static func isDuplicateGrokCompatibilityHook(_ bodyData: Data) -> Bool {
        guard let dictionary = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
        else { return false }

        return dictionary["hookEventName"] is String
            && dictionary["hook_event_name"] == nil
    }

    private static func hookDecodeDiagnostic(bodyData: Data, error: Error) -> HookDecodeDiagnostic {
        let jsonObject = try? JSONSerialization.jsonObject(with: bodyData)
        let dictionary = jsonObject as? [String: Any]
        let source = dictionary?["source"] as? String
        let hookEventName = dictionary?["hook_event_name"] as? String

        let keys = dictionary?
            .keys
            .sorted()
            .prefix(8)
            .joined(separator: ",") ?? "-"
        let topLevelType: String
        if jsonObject == nil {
            topLevelType = "invalid_json"
        } else if dictionary != nil {
            topLevelType = "object"
        } else if jsonObject is [Any] {
            topLevelType = "array"
        } else {
            topLevelType = "scalar"
        }

        let errorDescription = String(describing: error)
            .replacingOccurrences(of: "\n", with: " ")
        let detail = "body_bytes=\(bodyData.count) source=\(source ?? "-") hook=\(hookEventName ?? "-") top_level=\(topLevelType) keys=\(keys) error=\(errorDescription)"

        return HookDecodeDiagnostic(
            source: source,
            hookEventName: hookEventName,
            detail: detail
        )
    }

    private func sendResponse(connection: NWConnection, status: String, body: String) {
        TrafficCapture.logOutbound(route: "legacy", status: status, body: body)
        let response = "HTTP/1.1 \(status)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Restart the server on a new port. Updates Constants and restarts.
    /// hook-sender reads the port file at runtime; no hook reinstall needed.
    func restart(port newPort: UInt16) {
        stop()
        Constants.setServerPort(newPort)
        port = newPort
        retryCount = 0
        try? start()
    }

    func stop() {
        lifecycleState = .stopped
        stopRuntimePortFileMaintenance(removeOwnedFile: true)
        // Move the NWListener cancel to a background queue so the main
        // thread does not block if NWListener.cancel() hangs in kernel
        // cleanup. This happens when in-flight NWConnections are in a
        // degraded state (e.g. a hook-sender curl that closed mid-reply)
        // and used to leave the process in uninterruptible-sleep/exit
        // state on quit, stranding its CGEvent tap until reboot.
        let listenerToCancel = listener
        listener = nil
        DispatchQueue.global(qos: .utility).async {
            listenerToCancel?.cancel()
        }
    }

    func ensureRuntimePortFile() {
        guard isRunning else { return }
        writeRuntimePortFile()
    }

    static func runtimePortFileValue() -> UInt16? {
        guard let raw = try? String(contentsOfFile: runtimePortFile.path, encoding: .utf8),
              let value = UInt16(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return value
    }

    static func removeRuntimePortFileIfOwnedByCurrentProcess() {
        guard runtimePortFileOwnerValue() == currentProcessIdentifier else { return }
        try? FileManager.default.removeItem(at: runtimePortFile)
        try? FileManager.default.removeItem(at: runtimePortOwnerFile)
    }

    #if DEBUG
    static func setRuntimePortDirectoryForTesting(_ directory: URL?) {
        runtimePortDirectoryOverrideForTesting = directory
    }
    #endif

    private func startRuntimePortFileMaintenance() {
        writeRuntimePortFile()
        runtimePortFileTimer?.invalidate()
        let interval = runtimePortFileCheckInterval
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self, self.isRunning else { return }
            self.restoreRuntimePortFileIfNeeded()
        }
        timer.tolerance = interval / 4
        runtimePortFileTimer = timer
    }

    private func stopRuntimePortFileMaintenance(removeOwnedFile: Bool) {
        runtimePortFileTimer?.invalidate()
        runtimePortFileTimer = nil
        if removeOwnedFile {
            Self.removeRuntimePortFileIfOwnedByCurrentProcess()
        }
    }

    /// Performance: two small reads per second and no write while the files
    /// are right. They used to be replaced every second, all day (172,800
    /// file replacements a day).
    private func restoreRuntimePortFileIfNeeded() {
        guard Self.runtimePortFileValue() != port
            || Self.runtimePortFileOwnerValue() != Self.currentProcessIdentifier else { return }
        writeRuntimePortFile()
    }

    private func writeRuntimePortFile() {
        do {
            try FileManager.default.createDirectory(
                at: Self.runtimePortDirectory,
                withIntermediateDirectories: true
            )
            // The owner goes first: a new port file is never paired with the
            // previous, stopped owner.
            try Self.currentProcessIdentifier.write(
                to: Self.runtimePortOwnerFile,
                atomically: true,
                encoding: .utf8
            )
            try "\(port)".write(to: Self.runtimePortFile, atomically: true, encoding: .utf8)
        } catch {
            print("[masko-agent] Failed to write hook port file: \(error)")
        }
    }

    private static var runtimePortDirectory: URL {
        #if DEBUG
        if let runtimePortDirectoryOverrideForTesting {
            return runtimePortDirectoryOverrideForTesting
        }
        #endif
        return URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".masko-agent", isDirectory: true)
    }

    private static var runtimePortFile: URL {
        runtimePortDirectory.appendingPathComponent("port")
    }

    private static var runtimePortOwnerFile: URL {
        runtimePortDirectory.appendingPathComponent("port-owner")
    }

    private static var currentProcessIdentifier: String {
        "\(ProcessInfo.processInfo.processIdentifier)"
    }

    private static func runtimePortFileOwnerValue() -> String? {
        try? String(contentsOf: runtimePortOwnerFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    #if DEBUG
    private static var runtimePortDirectoryOverrideForTesting: URL?
    #endif

    deinit {
        runtimePortFileTimer?.invalidate()
        // Fire-and-forget cancel from deinit. If the app is exiting
        // and this hangs in the kernel, the process reaper will clean
        // up the background thread. What we must NOT do is block the
        // main thread waiting for cancel to return.
        let listenerToCancel = listener
        DispatchQueue.global(qos: .utility).async {
            listenerToCancel?.cancel()
        }
    }
}
