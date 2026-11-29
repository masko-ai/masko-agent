import Foundation
import Network

/// HTTP surface for the local `/v1/*` API.
///
/// | Route                | Purpose                                |
/// |----------------------|----------------------------------------|
/// | `POST /v1/hermes/events` | Push Hermes plugin events |
/// | `POST /v1/hermes/interactions` | Hold a Hermes clarify request for Masko |
/// | `POST /v1/opencode/events` | Push OpenCode plugin events |
/// | `POST /v1/opencode/interactions` | Hold an OpenCode question or permission for Masko |
/// | `GET /v1/debug/sessions` | Snapshot current agent sessions    |
/// | `GET /v1/debug/desktop-state` | Snapshot runtime state for terminal verification |
/// | `POST /v1/debug/surface-command` | Route a semantic surface command in development |
/// | `POST /v1/debug/interaction-response` | Resolve a live interaction in development |
/// | `POST /v1/debug/raw-input` | Publish a raw runtime input in development |
/// | `POST /v1/debug/connection-doctor/report` | Run and upload diagnostics |
/// | `POST /v1/debug/crash-test` | Authenticated deliberate crash for error tracking |
///
/// All routes require `Authorization: Bearer <token>` where the token
/// comes from ``HTTPToken``, the same token `/hook` requires. Only
/// `GET /health` is open.
///
/// These routes are **callback-driven**, not handled inline, so the
/// module that owns the ``EventBus`` (typically `AppStore`) can wire
/// them to bus methods.
extension LocalServer {
    /// Process an HTTP API route. Called from
    /// ``LocalServer/processRequest(_:connection:)`` before the legacy
    /// route switch. Returns `true` if the request was matched and
    /// handled, `false` if the caller should fall through to legacy
    /// routing.
    func handleHTTPAPIRouteIfMatching(
        firstLine: String,
        httpString: String,
        bodyData: Data,
        connection: NWConnection
    ) -> Bool {
        let parts = firstLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return false }
        let method = String(parts[0])
        let path = String(parts[1])
        guard path.hasPrefix("/v1/") else { return false }

        // Authorisation — required for every /v1/* route.
        let header = extractAuthorizationHeader(httpString)
        guard HTTPToken.validate(authorizationHeader: header) else {
            sendAPIResponse(connection, status: "401 Unauthorized", body: "Missing or invalid bearer token")
            return true
        }

        switch (method, path) {
        case ("POST", "/v1/debug/connection-doctor/report"):
            handleConnectionDoctorReport(connection: connection)
        case ("POST", "/v1/debug/crash-test"):
            handleDebugCrashTest(bodyData, connection: connection)
        case ("GET", "/v1/debug/sessions"):
            handleSessionsSnapshot(connection: connection)
        #if DEBUG
        case ("GET", "/v1/debug/desktop-state"):
            handleDebugDesktopState(connection: connection)
        case ("POST", "/v1/debug/surface-command"):
            handleDebugSurfaceCommand(bodyData, connection: connection)
        case ("POST", "/v1/debug/interaction-response"):
            handleDebugInteractionResponse(bodyData, connection: connection)
        case ("POST", "/v1/debug/raw-input"):
            handleDebugRawInput(bodyData, connection: connection)
        #endif
        case ("POST", "/v1/hermes/events"):
            handleHermesEvent(bodyData, connection: connection)
        case ("POST", "/v1/hermes/interactions"):
            handleHermesInteraction(bodyData, connection: connection)
        case ("POST", "/v1/opencode/events"):
            handleOpenCodeEvent(bodyData, connection: connection)
        case ("POST", "/v1/opencode/interactions"):
            handleOpenCodeInteraction(bodyData, connection: connection)
        default:
            sendAPIResponse(connection, status: "404 Not Found", body: "Unknown /v1 route")
        }
        return true
    }

    // MARK: - Route bodies

    private func handleHermesEvent(_ body: Data, connection: NWConnection) {
        guard let req = try? JSONDecoder().decode(HermesEventRequest.self, from: body) else {
            sendAPIResponse(connection, status: "400 Bad Request", body: "Expected Hermes event payload")
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            HookDiagnostics.shared.record(.init(
                receivedAt: Date(),
                stage: "local_server_decode",
                hookEventName: req.event ?? req.hookEventName,
                source: "hermes",
                assistantClientKind: "hermes",
                sessionId: req.sessionId,
                route: "/v1/hermes/events",
                connectorId: nil,
                status: "decoded",
                detail: nil
            ))
            guard let handler = self.onHermesEventReceived else {
                self.sendAPIResponse(connection, status: "503 Service Unavailable", body: "Hermes bridge not wired")
                return
            }
            handler(req)
            self.sendAPIResponse(connection, status: "202 Accepted", body: #"{"status":"accepted"}"#)
        }
    }

    private func handleHermesInteraction(_ body: Data, connection: NWConnection) {
        guard let request = try? JSONDecoder().decode(HermesInteractionRequest.self, from: body) else {
            sendAPIResponse(
                connection,
                status: "400 Bad Request",
                body: #"{"status":"error","error":"invalid_hermes_interaction"}"#
            )
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            guard let handler = self.onHermesInteractionReceived else {
                self.sendAPIResponse(
                    connection,
                    status: "503 Service Unavailable",
                    body: #"{"status":"unavailable"}"#
                )
                return
            }
            handler(request, connection)
        }
    }

    private func handleOpenCodeEvent(_ body: Data, connection: NWConnection) {
        guard let request = try? JSONDecoder().decode(OpenCodeEventRequest.self, from: body) else {
            sendAPIResponse(connection, status: "400 Bad Request", body: "Expected OpenCode event payload")
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            HookDiagnostics.shared.record(.init(
                receivedAt: Date(),
                stage: "local_server_decode",
                hookEventName: request.event,
                source: "opencode",
                assistantClientKind: "opencode",
                sessionId: request.sessionId,
                route: "/v1/opencode/events",
                connectorId: nil,
                status: "decoded",
                detail: request.pluginVersion
            ))
            guard let handler = self.onOpenCodeEventReceived else {
                self.sendAPIResponse(connection, status: "503 Service Unavailable", body: "OpenCode bridge not wired")
                return
            }
            handler(request)
            self.sendAPIResponse(connection, status: "202 Accepted", body: #"{"status":"accepted"}"#)
        }
    }

    private func handleOpenCodeInteraction(_ body: Data, connection: NWConnection) {
        guard let request = try? JSONDecoder().decode(OpenCodeInteractionRequest.self, from: body) else {
            sendAPIResponse(
                connection,
                status: "400 Bad Request",
                body: #"{"status":"error","error":"invalid_opencode_interaction"}"#
            )
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { connection.cancel(); return }
            guard let handler = self.onOpenCodeInteractionReceived else {
                self.sendAPIResponse(connection, status: "503 Service Unavailable", body: #"{"status":"unavailable"}"#)
                return
            }
            handler(request, connection)
        }
    }

    /// `GET /v1/debug/sessions` - read-only live snapshot of agent session
    /// state and token totals, so the running app can be inspected via curl
    /// (e.g. to watch tokens tick up mid-session, or confirm a stuck session
    /// released). Callback-driven so this layer stays decoupled from the
    /// stores; `AppStore` supplies the snapshot from SessionStore + TokenLedger.
    private func handleSessionsSnapshot(connection: NWConnection) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let handler = self.onSessionsSnapshotRequested else {
                self.sendAPIResponse(connection, status: "503 Service Unavailable", body: "Sessions snapshot not wired")
                return
            }
            handler { [weak self] response in
                self?.sendJSON(
                    connection,
                    status: "200 OK",
                    fallbackBody: #"{"sessions":[],"error":"encode_failed"}"#,
                    response
                )
            }
        }
    }

    private func handleConnectionDoctorReport(connection: NWConnection) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let handler = self.onConnectionDoctorReportRequested else {
                self.sendAPIResponse(connection, status: "503 Service Unavailable", body: "Connection doctor not wired")
                return
            }
            handler { [weak self] response in
                self?.sendJSON(
                    connection,
                    status: response.status == "sent" ? "200 OK" : "500 Internal Server Error",
                    response
                )
            }
        }
    }

    #if DEBUG
    private func handleDebugDesktopState(connection: NWConnection) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let handler = self.onDebugDesktopStateRequested else {
                self.sendAPIResponse(
                    connection,
                    status: "503 Service Unavailable",
                    body: #"{"status":"error","error":"desktop_state_not_wired"}"#
                )
                return
            }
            self.sendJSON(connection, status: "200 OK", failureStatus: "500 Internal Server Error", handler())
        }
    }

    private func handleDebugSurfaceCommand(_ body: Data, connection: NWConnection) {
        guard let request = try? JSONDecoder().decode(DebugSurfaceCommandRequest.self, from: body),
              let command = request.resolvedCommand else {
            sendAPIResponse(
                connection,
                status: "400 Bad Request",
                body: #"{"status":"error","error":"invalid_surface_command"}"#
            )
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let handler = self.onDebugSurfaceCommandRequested else {
                self.sendAPIResponse(
                    connection,
                    status: "503 Service Unavailable",
                    body: #"{"status":"error","error":"surface_command_not_wired"}"#
                )
                return
            }
            self.sendDebugRuntimeActionResponse(
                connection,
                handled: handler(command)
            )
        }
    }

    private func handleDebugInteractionResponse(_ body: Data, connection: NWConnection) {
        guard let request = try? JSONDecoder().decode(DebugInteractionResponseRequest.self, from: body),
              request.isValid else {
            sendAPIResponse(
                connection,
                status: "400 Bad Request",
                body: #"{"status":"error","error":"invalid_interaction_response"}"#
            )
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let handler = self.onDebugInteractionResponseRequested else {
                self.sendAPIResponse(
                    connection,
                    status: "503 Service Unavailable",
                    body: #"{"status":"error","error":"interaction_response_not_wired"}"#
                )
                return
            }
            self.sendDebugRuntimeActionResponse(
                connection,
                handled: handler(request)
            )
        }
    }

    private func handleDebugRawInput(_ body: Data, connection: NWConnection) {
        guard let request = try? JSONDecoder().decode(DebugRawInputRequest.self, from: body),
              request.isValid else {
            sendAPIResponse(
                connection,
                status: "400 Bad Request",
                body: #"{"status":"error","error":"invalid_raw_input"}"#
            )
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard let handler = self.onDebugRawInputRequested else {
                self.sendAPIResponse(
                    connection,
                    status: "503 Service Unavailable",
                    body: #"{"status":"error","error":"raw_input_not_wired"}"#
                )
                return
            }
            handler(request.name, request.value)
            self.sendAPIResponse(
                connection,
                status: "202 Accepted",
                body: #"{"status":"accepted"}"#
            )
        }
    }
    #endif

    private func handleDebugCrashTest(_ body: Data, connection: NWConnection) {
        guard CrashDiagnosticsService.shared.isCrashTestEndpointEnabled else {
            sendAPIResponse(
                connection,
                status: "403 Forbidden",
                body: #"{"status":"disabled","error":"crash_test_endpoint_disabled"}"#
            )
            return
        }

        let request: DebugCrashTestRequest
        if body.isEmpty {
            request = DebugCrashTestRequest(trigger: nil)
        } else {
            do {
                request = try JSONDecoder().decode(DebugCrashTestRequest.self, from: body)
            } catch {
                sendAPIResponse(connection, status: "400 Bad Request", body: #"{"status":"error","error":"invalid_json"}"#)
                return
            }
        }

        let trigger: String
        do {
            trigger = try request.validatedTrigger(defaultValue: "local_http_endpoint")
        } catch {
            sendAPIResponse(connection, status: "400 Bad Request", body: #"{"status":"error","error":"invalid_trigger"}"#)
            return
        }
        let response = DebugCrashTestResponse(
            status: "accepted",
            trigger: trigger,
            crashAfterSeconds: 1
        )
        sendJSON(connection, status: "202 Accepted", response)
        DispatchQueue.main.async {
            CrashDiagnosticsService.shared.triggerPostHogTestCrash(trigger: trigger)
        }
    }

    // MARK: - HTTP helpers

    func extractAuthorizationHeader(_ httpString: String) -> String? {
        let lines = httpString.components(separatedBy: "\r\n")
        for line in lines where line.lowercased().hasPrefix("authorization:") {
            let value = String(line.dropFirst("authorization:".count))
            return value.trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private func sendAPIResponse(_ connection: NWConnection, status: String, body: String) {
        TrafficCapture.logOutbound(route: "/v1", status: status, body: body)
        let response = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Sends a Codable body. When encoding fails it sends `fallbackBody`
    /// with `failureStatus`, so each route keeps its own failure contract.
    private func sendJSON<T: Encodable>(
        _ connection: NWConnection,
        status: String,
        failureStatus: String? = nil,
        fallbackBody: String = #"{"status":"error","error":"encode_failed"}"#,
        _ value: T
    ) {
        if let data = try? JSONEncoder().encode(value),
           let body = String(data: data, encoding: .utf8) {
            sendAPIResponse(connection, status: status, body: body)
        } else {
            sendAPIResponse(connection, status: failureStatus ?? status, body: fallbackBody)
        }
    }

    #if DEBUG
    private func sendDebugRuntimeActionResponse(
        _ connection: NWConnection,
        handled: Bool
    ) {
        let status = handled ? "handled" : "passed_through"
        sendAPIResponse(
            connection,
            status: "200 OK",
            body: #"{"status":"\#(status)","handled":\#(handled)}"#
        )
    }
    #endif
}

// MARK: - Payload types

/// Response for `POST /v1/debug/connection-doctor/report`.
struct ConnectionDoctorReportResponse: Codable {
    let status: String          // "sent" | "error"
    let shortCode: String?
    let error: String?
}

/// Request for `POST /v1/debug/crash-test`.
struct DebugCrashTestRequest: Codable {
    let trigger: String?

    func validatedTrigger(defaultValue: String) throws -> String {
        let value = trigger?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty else { return defaultValue }
        guard value.count <= 80 else { throw ValidationError.invalidTrigger }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.:-")
        guard value.rangeOfCharacter(from: allowed.inverted) == nil else {
            throw ValidationError.invalidTrigger
        }
        return value
    }

    enum ValidationError: Error {
        case invalidTrigger
    }
}

/// Response for `POST /v1/debug/crash-test`.
struct DebugCrashTestResponse: Codable {
    let status: String          // "accepted"
    let trigger: String
    let crashAfterSeconds: Int
}

#if DEBUG
struct DebugDesktopAppState: Codable, Equatable {
    let appId: String
    let running: Bool
}

struct DebugDesktopStatsState: Codable, Equatable {
    let isVisible: Bool
    let sourceAppIds: [String]
    let activeSessionCount: Int
    let runningSessionCount: Int
    let activeSubagentCount: Int
    let compactCount: Int
    let activeInteractionCount: Int
}

struct DebugDesktopInteractionState: Codable, Equatable {
    let id: String
    let kind: String
    let sourceId: String
    let sessionId: String?
}

struct DebugDesktopMascotRequestState: Codable, Equatable {
    let id: String
    let source: String
    let appId: String?
    let input: String
    let isWinner: Bool
}

struct DebugDesktopHealthState: Codable, Equatable {
    let appId: String
    let status: String
    let phase: String
    let reason: String?
}

struct DebugDesktopConnectorState: Codable, Equatable {
    let connectorId: String
    let active: Bool
    let ownerCount: Int
}

struct DebugDesktopIDEState: Codable, Equatable {
    let command: String
    let state: String
    let failureKind: String?
}

struct DebugDesktopRuntimeState: Codable, Equatable {
    let localServerLifecycle: String
    let localServerPort: UInt16
    let connectors: [DebugDesktopConnectorState]
    let hookRoutes: [String: String]
    let hookRoutingCounts: [String: Int]
    let ideStatusRefreshCompleted: Bool
    let ideExtensions: [DebugDesktopIDEState]
    let ideProbeFailureCount: Int
}

struct DebugDesktopStateResponse: Codable, Equatable {
    let status: String
    let capturedAt: Date
    let apps: [DebugDesktopAppState]
    let sessions: [SessionSnapshot]
    let stats: DebugDesktopStatsState
    let interactions: [DebugDesktopInteractionState]
    let mascotRequests: [DebugDesktopMascotRequestState]
    let health: [DebugDesktopHealthState]
    var runtime: DebugDesktopRuntimeState? = nil
}

struct DebugSurfaceCommandRequest: Codable {
    let command: String
    let index: Int?

    var resolvedCommand: MaskoSurfaceCommand? {
        switch command {
        case "next": return .next
        case "previous": return .previous
        case "confirm": return .confirm
        case "exit": return .exit
        case "focus": return .focus
        case "expand": return .expand
        case "collapse": return .collapse
        case "select":
            guard let index, (0...8).contains(index) else { return nil }
            return .select(index)
        default:
            return nil
        }
    }
}

struct DebugInteractionResponseRequest: Codable {
    enum Action: String, Codable {
        case allow
        case deny
        case answers
        case feedback
    }

    let interactionId: UUID?
    let action: Action
    let answers: [String: String]?
    let feedback: String?

    var isValid: Bool {
        switch action {
        case .allow, .deny:
            return answers == nil && feedback == nil
        case .answers:
            return answers?.isEmpty == false && feedback == nil
        case .feedback:
            return feedback?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                && answers == nil
        }
    }
}

struct DebugRawInputRequest: Codable {
    let name: String
    let value: ConditionValue

    var isValid: Bool {
        MaskoRuntimeLimits.isValidSharedIdentifier(name)
    }
}
#endif

/// One session row in `GET /v1/debug/sessions`.
struct SessionSnapshot: Codable, Equatable {
    let sessionId: String
    let source: String
    let phase: String           // "idle" | "running" | "compacting"
    let status: String          // "active" | "ended"
    let projectName: String?
    let activeSubagentCount: Int
    let lastEventAgeSeconds: Double?
    let sessionTokens: Int
    /// The last tool the agent named, and the canvas inputs it drives, most
    /// specific first: what to put in a canvas to react to that tool.
    var lastToolName: String? = nil
    var lastToolInputs: [String]? = nil
    var title: String? = nil
    var hostSessionId: String? = nil
}

/// Response for `GET /v1/debug/sessions`: live session + token snapshot.
struct SessionsSnapshotResponse: Codable {
    let sessions: [SessionSnapshot]
    let lifetimeTokens: Int
    let todayTokens: Int
}
