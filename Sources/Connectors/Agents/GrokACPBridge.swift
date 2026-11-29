import Foundation

enum GrokACPBridgeError: LocalizedError {
    case executableNotFound
    case invalidMessage
    case notRunning
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .executableNotFound:
            return "Grok Build is not installed."
        case .invalidMessage:
            return "Grok Build returned an invalid ACP message."
        case .notRunning:
            return "The Grok Build ACP bridge is not running."
        case let .requestFailed(message):
            return "Grok Build rejected an ACP request: \(message)"
        }
    }
}

enum GrokACPRequestID: Hashable, Sendable {
    case integer(Int)
    case string(String)

    init?(jsonValue: Any) {
        if let value = jsonValue as? Int {
            self = .integer(value)
        } else if let value = jsonValue as? String {
            self = .string(value)
        } else {
            return nil
        }
    }

    var jsonValue: Any {
        switch self {
        case let .integer(value): value
        case let .string(value): value
        }
    }
}

struct GrokACPIncomingInteraction: @unchecked Sendable {
    let requestID: GrokACPRequestID
    let method: String
    let params: [String: Any]
}

enum GrokACPProtocol {
    static func interaction(from object: [String: Any]) -> GrokACPIncomingInteraction? {
        guard let requestIDValue = object["id"],
              let requestID = GrokACPRequestID(jsonValue: requestIDValue),
              let (method, params) = methodAndParams(of: object) else {
            return nil
        }

        guard [
            "x.ai/ask_user_question",
            "session/request_permission",
            "x.ai/exit_plan_mode",
        ].contains(method) else { return nil }

        return GrokACPIncomingInteraction(
            requestID: requestID,
            method: method,
            params: params
        )
    }

    static func resolvedToolCallID(from object: [String: Any]) -> String? {
        guard let (method, params) = methodAndParams(of: object),
              method == "x.ai/session_notification",
              let update = params["update"] as? [String: Any],
              update["sessionUpdate"] as? String == "interaction_resolved" else {
            return nil
        }
        return update["tool_call_id"] as? String
    }

    /// Grok wraps its own methods in an `_x.ai/` envelope, either nesting
    /// the real method and params or prefixing the method with an underscore.
    private static func methodAndParams(of object: [String: Any]) -> (String, [String: Any])? {
        guard let outerMethod = object["method"] as? String,
              let outerParams = object["params"] as? [String: Any] else {
            return nil
        }
        guard outerMethod.hasPrefix("_x.ai/") else { return (outerMethod, outerParams) }
        if let wrappedMethod = outerParams["method"] as? String,
           let wrappedParams = outerParams["params"] as? [String: Any] {
            return (wrappedMethod, wrappedParams)
        }
        return (String(outerMethod.dropFirst()), outerParams)
    }
}

/// ACP subscriber for Grok Build's shared leader.
///
/// Grok's hook stream remains the lifecycle source. This bridge subscribes to
/// those hook-discovered sessions so Masko can answer interactive requests
/// without taking ownership away from the terminal client. Grok broadcasts a
/// pending interaction to every subscriber and accepts the first response.
actor GrokACPBridge {
    typealias InteractionHandler = @MainActor @Sendable (GrokACPIncomingInteraction) -> Void
    typealias ResolutionHandler = @MainActor @Sendable (String) -> Void

    private let executableURL: URL?
    private var process: Process?
    private var inputHandle: FileHandle?
    private var outputBuffer = Data()
    private var standardError = Data()
    private var nextRequestID = 1
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var initialized = false
    private var startTask: Task<Void, Error>?
    private var subscribedSessions: Set<String> = []
    private var interactionHandler: InteractionHandler?
    private var resolutionHandler: ResolutionHandler?

    init(executableURL: URL? = GrokACPBridge.resolveExecutable()) {
        self.executableURL = executableURL
    }

    func setHandlers(
        interaction: @escaping InteractionHandler,
        resolution: @escaping ResolutionHandler
    ) {
        interactionHandler = interaction
        resolutionHandler = resolution
    }

    func start() async throws {
        if initialized { return }
        if let startTask {
            try await startTask.value
            return
        }

        let task = Task { try await self.launchAndInitialize() }
        startTask = task
        do {
            try await task.value
            initialized = true
            startTask = nil
        } catch {
            startTask = nil
            stop()
            throw error
        }
    }

    func subscribe(sessionID: String, cwd: String?) async throws {
        guard !sessionID.isEmpty,
              let cwd,
              !cwd.isEmpty else { return }
        try await start()
        guard !subscribedSessions.contains(sessionID) else { return }

        let params = Self.loadSessionParams(sessionID: sessionID, cwd: cwd)
        _ = try await request(method: "session/load", params: params)
        subscribedSessions.insert(sessionID)
    }

    static func loadSessionParams(sessionID: String, cwd: String) -> [String: Any] {
        [
            "sessionId": sessionID,
            "cwd": cwd,
            "mcpServers": [],
        ]
    }

    func respond(to requestID: GrokACPRequestID, result: [String: Any]) {
        guard process?.isRunning == true else { return }
        try? write([
            "jsonrpc": "2.0",
            "id": requestID.jsonValue,
            "result": result,
        ])
    }

    func stop() {
        let child = process
        process = nil
        inputHandle = nil
        initialized = false
        startTask = nil
        subscribedSessions.removeAll()
        outputBuffer.removeAll(keepingCapacity: false)
        if let output = child?.standardOutput as? Pipe {
            output.fileHandleForReading.readabilityHandler = nil
        }
        if let error = child?.standardError as? Pipe {
            error.fileHandleForReading.readabilityHandler = nil
        }
        if child?.isRunning == true {
            child?.terminate()
        }
        failPending(with: GrokACPBridgeError.notRunning)
    }

    private func launchAndInitialize() async throws {
        guard let executableURL else {
            throw GrokACPBridgeError.executableNotFound
        }

        outputBuffer.removeAll(keepingCapacity: true)
        standardError.removeAll(keepingCapacity: true)
        let input = Pipe()
        let output = Pipe()
        let error = Pipe()
        let child = Process()
        child.executableURL = executableURL
        child.arguments = ["agent", "--leader", "stdio"]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = error

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { await self?.receiveStandardOutput(data) }
        }
        error.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            Task { await self?.receiveStandardError(data) }
        }
        child.terminationHandler = { [weak self] terminated in
            Task { await self?.processDidTerminate(status: terminated.terminationStatus) }
        }

        try child.run()
        process = child
        inputHandle = input.fileHandleForWriting

        _ = try await request(
            method: "initialize",
            params: [
                "protocolVersion": "1",
                "clientCapabilities": [
                    "fs": [
                        "readTextFile": false,
                        "writeTextFile": false,
                    ],
                    "terminal": false,
                ],
                "clientInfo": [
                    "name": AppIdentity.analyticsProduct,
                    "title": AppIdentity.productName,
                    "version": DesktopClientMetadata.version,
                ],
            ]
        )
    }

    private func request(method: String, params: [String: Any]) async throws -> Data {
        guard process?.isRunning == true else {
            throw GrokACPBridgeError.notRunning
        }
        let requestID = nextRequestID
        nextRequestID += 1
        return try await withCheckedThrowingContinuation { continuation in
            pending[requestID] = continuation
            do {
                try write([
                    "jsonrpc": "2.0",
                    "id": requestID,
                    "method": method,
                    "params": params,
                ])
            } catch {
                pending.removeValue(forKey: requestID)?.resume(throwing: error)
            }
        }
    }

    private func write(_ object: [String: Any]) throws {
        guard let inputHandle else { throw GrokACPBridgeError.notRunning }
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(0x0A)
        try inputHandle.write(contentsOf: data)
    }

    private func receiveStandardOutput(_ data: Data) {
        outputBuffer.append(data)
        while let newline = outputBuffer.firstIndex(of: 0x0A) {
            let line = outputBuffer[..<newline]
            outputBuffer.removeSubrange(...newline)
            guard !line.isEmpty else { continue }
            processLine(Data(line))
        }
    }

    private func processLine(_ data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        if let responseID = object["id"] as? Int,
           object["method"] == nil,
           let continuation = pending.removeValue(forKey: responseID) {
            if let error = object["error"] as? [String: Any] {
                let message = error["message"] as? String ?? "unknown ACP error"
                continuation.resume(throwing: GrokACPBridgeError.requestFailed(message))
            } else {
                continuation.resume(returning: data)
            }
            return
        }

        if let interaction = GrokACPProtocol.interaction(from: object),
           let interactionHandler {
            Task { @MainActor in interactionHandler(interaction) }
            return
        }

        if let toolCallID = GrokACPProtocol.resolvedToolCallID(from: object),
           let resolutionHandler {
            Task { @MainActor in resolutionHandler(toolCallID) }
        }
    }

    private func receiveStandardError(_ data: Data) {
        standardError.append(data)
        if standardError.count > 65_536 {
            standardError.removeFirst(standardError.count - 65_536)
        }
    }

    private func processDidTerminate(status: Int32) {
        guard process != nil else { return }
        process = nil
        inputHandle = nil
        initialized = false
        startTask = nil
        subscribedSessions.removeAll()
        let stderr = String(data: standardError, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = stderr?.isEmpty == false ? stderr! : "exit status \(status)"
        failPending(with: GrokACPBridgeError.requestFailed(detail))
    }

    private func failPending(with error: Error) {
        let continuations = pending.values
        pending.removeAll()
        for continuation in continuations {
            continuation.resume(throwing: error)
        }
    }

    nonisolated static func resolveExecutable() -> URL? {
        LocalBinaryResolver.resolve(
            "grok",
            explicitPaths: [
                "\(NSHomeDirectory())/.grok/bin/grok",
                "\(NSHomeDirectory())/.local/bin/grok",
                "/opt/homebrew/bin/grok",
                "/usr/local/bin/grok",
            ]
        ).map { URL(fileURLWithPath: $0) }
    }
}
