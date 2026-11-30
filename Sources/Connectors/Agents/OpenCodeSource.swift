import Foundation
import Network

struct OpenCodeQuestionOption: Codable, Equatable {
    let label: String
    let description: String?
}

struct OpenCodeQuestion: Codable, Equatable {
    let question: String
    let header: String?
    let options: [OpenCodeQuestionOption]
    let multiple: Bool?
    let custom: Bool?
}

struct OpenCodeInteractionRequest: Codable {
    enum Kind: String, Codable {
        case question
        case permission
    }

    let kind: Kind
    let requestId: String
    let sessionId: String?
    let cwd: String?
    let version: String?
    let questions: [OpenCodeQuestion]?
    let permission: String?
    let patterns: [String]?
    let metadata: [String: AnyCodable]?
    let always: [String]?
    let shellPid: Int?

    enum CodingKeys: String, CodingKey {
        case kind
        case requestId = "request_id"
        case sessionId = "session_id"
        case cwd
        case version
        case questions
        case permission
        case patterns
        case metadata
        case always
        case shellPid = "shell_pid"
    }
}

struct OpenCodeEventRequest: Codable {
    let event: String?
    let sessionId: String?
    let cwd: String?
    let status: String?
    let version: String?
    let model: String?
    let toolName: String?
    let toolInput: [String: AnyCodable]?
    let toolResponse: [String: AnyCodable]?
    let toolUseId: String?
    let message: String?
    let reason: String?
    let shellPid: Int?
    let payload: [String: AnyCodable]?
    let pluginVersion: String?

    enum CodingKeys: String, CodingKey {
        case event
        case sessionId = "session_id"
        case cwd
        case status
        case version
        case model
        case toolName = "tool_name"
        case toolInput = "tool_input"
        case toolResponse = "tool_response"
        case toolUseId = "tool_use_id"
        case message
        case reason
        case shellPid = "shell_pid"
        case payload
        case pluginVersion = "plugin_version"
    }
}

/// An OpenCode held request: the plugin waits for one answer.
protocol OpenCodeHeldTransport: SourceClosableTransport {
    /// Runs `handler` once the request is over, answered or closed.
    func onEnd(_ handler: @escaping () -> Void)
}

final class OpenCodeQuestionTransport: OpenCodeHeldTransport {
    let capabilities: Set<ResponseCapability> = [.textInput, .updatedInput]

    private let held: HeldHTTPConnection
    private let questions: [OpenCodeQuestion]
    private let reply = ReplyOnce()

    init(connection: NWConnection, questions: [OpenCodeQuestion]) {
        self.held = HeldHTTPConnection(connection: connection)
        self.questions = questions
        OpenCodeHeldReply.watch(held, reply: reply)
    }

    var isAlive: Bool { reply.isAlive }

    /// A question has no allow or deny: either one closes it (invariant I01).
    func sendDecision(_ decision: PermissionDecision) {
        cancel()
    }

    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {
        let rawAnswers = updatedInput["answers"] as? [String: String] ?? [:]
        sendJSON([
            "status": "answered",
            "answers": Self.answers(questions: questions, rawAnswers: rawAnswers),
        ])
    }

    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {
        cancel()
    }

    func cancel() {
        sendJSON(["status": "dismissed"])
    }

    func closeFromSource() {
        sendJSON(["status": "superseded"])
    }

    func onRemoteClose(_ handler: @escaping () -> Void) {
        reply.onRemoteClose(handler)
    }

    func onEnd(_ handler: @escaping () -> Void) {
        reply.onEnd(handler)
    }

    static func answers(
        questions: [OpenCodeQuestion],
        rawAnswers: [String: String]
    ) -> [[String]] {
        questions.map { question in
            guard let untrimmed = rawAnswers[question.question], !untrimmed.isEmpty else { return [] }
            let raw = untrimmed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard question.multiple == true else { return raw.isEmpty ? [] : [raw] }

            // The card joins the picked labels, sorted, with ", " (see
            // RequestInteractionState.buildAnswers). Labels can hold commas,
            // so the answer is read back as the labels it was built from
            // (invariant I37); only typed text falls back to a comma split.
            let labels = question.options.map(\.label)
            for candidate in [untrimmed, raw] where !candidate.isEmpty {
                if let picked = labelsJoined(as: candidate, from: labels) { return picked }
            }
            guard !raw.isEmpty else { return [] }
            let selections = raw.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return selections.isEmpty ? [raw] : selections
        }
    }

    /// The labels whose sorted ", " join is `answer`: the fewest labels when
    /// more than one set gives it, nil when none does. Up to 12 labels.
    static func labelsJoined(as answer: String, from labels: [String]) -> [String]? {
        let unique = Array(Set(labels)).sorted()
        guard !unique.isEmpty, unique.count <= 12 else { return nil }
        var best: [String]?
        for mask in 1..<(1 << unique.count) {
            let picked = unique.indices.filter { mask & (1 << $0) != 0 }.map { unique[$0] }
            guard picked.count < (best?.count ?? .max), picked.joined(separator: ", ") == answer else { continue }
            best = picked
        }
        return best
    }

    private func sendJSON(_ object: [String: Any]) {
        OpenCodeHeldReply.send(object, held: held, reply: reply)
    }
}

final class OpenCodePermissionTransport: OpenCodeHeldTransport {
    let capabilities: Set<ResponseCapability> = [.permissionResponse, .updatedPermissions]

    private let held: HeldHTTPConnection
    private let reply = ReplyOnce()

    init(connection: NWConnection) {
        self.held = HeldHTTPConnection(connection: connection)
        OpenCodeHeldReply.watch(held, reply: reply)
    }

    var isAlive: Bool { reply.isAlive }

    func sendDecision(_ decision: PermissionDecision) {
        send(reply: decision == .allow ? "once" : "reject")
    }

    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {
        send(reply: "once")
    }

    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {
        send(reply: "always")
    }

    func cancel() {
        send(reply: "reject")
    }

    func closeFromSource() {
        OpenCodeHeldReply.send(["status": "superseded"], held: held, reply: reply)
    }

    func onRemoteClose(_ handler: @escaping () -> Void) {
        reply.onRemoteClose(handler)
    }

    func onEnd(_ handler: @escaping () -> Void) {
        reply.onEnd(handler)
    }

    private func send(reply answer: String) {
        OpenCodeHeldReply.send(["status": "answered", "reply": answer], held: held, reply: reply)
    }
}

/// The plugin's held request gets exactly one JSON answer. A second answer
/// only closes the connection.
private enum OpenCodeHeldReply {
    static func send(_ object: [String: Any], held: HeldHTTPConnection, reply: ReplyOnce) {
        guard reply.resolve() else {
            held.connection.cancel()
            return
        }
        held.sendJSON(object)
    }

    /// Watches the held request from the start, so every party that
    /// registers later hears the plugin hang up.
    static func watch(_ held: HeldHTTPConnection, reply: ReplyOnce) {
        held.monitorClose { [weak reply] in reply?.closeFromRemote(onMainQueue: true) }
    }
}

/// Local authenticated bridge for OpenCode's global JavaScript plugin.
@MainActor
final class OpenCodeSource: AgentEventConnector, InteractionConnector {
    let id = "opencode-plugin"

    var onEvent: ((AgentEvent) -> Void)?
    var onInteraction: ((ConnectorInteraction) async -> Void)?

    private weak var localServer: LocalServer?
    private var transports: [String: any OpenCodeHeldTransport] = [:]

    /// The open request ids, for the invariant tests.
    var openRequestIDsForTesting: Set<String> { Set(transports.keys) }
    private var sessionDirectories: [String: String] = [:]
    private var recentEventKeys: [String: Date] = [:]

    init(localServer: LocalServer? = nil) {
        self.localServer = localServer
    }

    func start() throws {
        localServer?.onOpenCodeEventReceived = { [weak self] request in self?.handle(request) }
        localServer?.onOpenCodeInteractionReceived = { [weak self] request, connection in
            self?.handleInteraction(request, connection: connection)
        }
    }

    func stop() {
        localServer?.onOpenCodeEventReceived = nil
        localServer?.onOpenCodeInteractionReceived = nil
        transports.values.forEach { $0.closeFromSource() }
        transports.removeAll()
        sessionDirectories.removeAll()
        recentEventKeys.removeAll()
    }

    func handle(_ request: OpenCodeEventRequest) {
        if let sessionId = request.sessionId,
           let cwd = request.cwd?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cwd.isEmpty {
            sessionDirectories[sessionId] = cwd
        }
        if OpenCodeEventMapper.resolvesInteraction(request), let id = request.toolUseId {
            transports.removeValue(forKey: id)?.closeFromSource()
        }
        guard let event = OpenCodeEventMapper.agentEvent(from: request), shouldEmit(event) else { return }
        onEvent?(event)
    }

    func handleInteraction(_ request: OpenCodeInteractionRequest, connection: NWConnection) {
        guard request.version == OpenCodeCompatibility.testedVersion else {
            sendUnavailable(connection)
            return
        }
        let requestID = request.requestId
        let transport: any OpenCodeHeldTransport
        let interactionRequest: InteractionRequest

        switch request.kind {
        case .question:
            let questions = request.questions ?? []
            guard !questions.isEmpty else { sendUnavailable(connection); return }
            let questionTransport = OpenCodeQuestionTransport(connection: connection, questions: questions)
            transport = questionTransport
            let rawQuestions: [[String: Any]] = questions.map { question in
                [
                    "question": question.question,
                    "header": question.header ?? "OpenCode",
                    "options": question.options.map { option in
                        ["label": option.label, "description": option.description ?? ""]
                    },
                    "multiSelect": question.multiple ?? false,
                ]
            }
            interactionRequest = InteractionRequest(
                id: UUID(),
                sessionId: request.sessionId,
                toolName: "AskUserQuestion",
                toolInput: ["questions": AnyCodable(rawQuestions)],
                toolUseId: requestID,
                shellPid: request.shellPid,
                projectDir: request.cwd ?? request.sessionId.flatMap { sessionDirectories[$0] },
                source: "opencode",
                assistantDisplayName: "OpenCode"
            )
        case .permission:
            let permissionTransport = OpenCodePermissionTransport(connection: connection)
            transport = permissionTransport
            let permission = request.permission?.trimmingCharacters(in: .whitespacesAndNewlines)
            let toolName = permission?.isEmpty == false ? permission! : "OpenCodePermission"
            var input = request.metadata ?? [:]
            input["patterns"] = AnyCodable(request.patterns ?? [])
            let alwaysRules = request.always ?? request.patterns ?? []
            let suggestions: [AnyCodable] = alwaysRules.isEmpty ? [] : [AnyCodable([
                "type": "addRules",
                "destination": "localSettings",
                "behavior": "allow",
                "rules": alwaysRules.map { ["toolName": toolName, "ruleContent": $0] },
            ])]
            interactionRequest = InteractionRequest(
                id: UUID(),
                sessionId: request.sessionId,
                toolName: toolName,
                toolInput: input,
                toolUseId: requestID,
                permissionSuggestions: suggestions,
                shellPid: request.shellPid,
                projectDir: request.cwd ?? request.sessionId.flatMap { sessionDirectories[$0] },
                source: "opencode",
                title: "OpenCode permission",
                message: request.patterns?.joined(separator: "\n"),
                assistantDisplayName: "OpenCode"
            )
        }

        transports[requestID]?.closeFromSource()
        transports[requestID] = transport
        // The map holds only unanswered requests (invariant I27).
        transport.onEnd { [weak self, weak transport] in
            guard let self, let transport, self.transports[requestID] === transport else { return }
            self.transports.removeValue(forKey: requestID)
        }
        guard let onInteraction else { transport.cancel(); return }
        Task { await onInteraction(ConnectorInteraction(
            sourceId: id,
            request: interactionRequest,
            transport: transport
        )) }
    }

    private func shouldEmit(_ event: AgentEvent) -> Bool {
        // OpenCode ends a turn twice, `session.status` idle then `session.idle`:
        // both are one Stop, so the status does not tell them apart.
        let status = event.eventType == .stop ? "" : (event.status ?? "")
        // Without a tool call id, what the event is about tells two events
        // apart, so only true repeats are dropped (invariant I32).
        let content = event.toolUseId?.isEmpty == false
            ? ""
            : [event.toolName ?? "", event.message ?? "", AgentEvent.stableDigest(event.toolInput)].joined(separator: "|")
        let key = [event.hookEventName, event.sessionId ?? "", event.toolUseId ?? "", status, content]
            .joined(separator: "|")
        let now = Date()
        recentEventKeys = recentEventKeys.filter { now.timeIntervalSince($0.value) <= 1 }
        guard recentEventKeys[key] == nil else { return false }
        recentEventKeys[key] = now
        return true
    }

    private func sendUnavailable(_ connection: NWConnection) {
        HeldHTTPConnection(connection: connection).send(
            status: "409 Conflict",
            body: Data(#"{"status":"unavailable"}"#.utf8)
        )
    }
}

enum OpenCodeEventMapper {
    static func agentEvent(from request: OpenCodeEventRequest) -> AgentEvent? {
        guard let name = normalizedHookName(request) else { return nil }
        return AgentEvent(
            hookEventName: name,
            sessionId: request.sessionId,
            cwd: request.cwd,
            toolName: normalizedToolName(request),
            toolInput: request.toolInput,
            toolResponse: request.toolResponse,
            toolUseId: request.toolUseId,
            message: request.message,
            title: defaultTitle(request),
            notificationType: request.event,
            source: "opencode",
            reason: request.reason,
            status: request.status,
            model: request.model,
            shellPid: request.shellPid
        )
    }

    static func resolvesInteraction(_ request: OpenCodeEventRequest) -> Bool {
        ["question.replied", "question.rejected", "permission.replied"].contains(request.event)
    }

    private static func normalizedHookName(_ request: OpenCodeEventRequest) -> String? {
        switch request.event {
        case "session.created": return HookEventType.sessionStart.rawValue
        case "session.deleted": return HookEventType.sessionEnd.rawValue
        case "session.status":
            return request.status == "idle" ? HookEventType.stop.rawValue : HookEventType.turnStarted.rawValue
        case "session.idle": return HookEventType.stop.rawValue
        case "session.error":
            return request.reason == "MessageAbortedError"
                ? HookEventType.interrupt.rawValue
                : HookEventType.stopFailure.rawValue
        case "chat.message": return HookEventType.userPromptSubmit.rawValue
        case "tool.execute.before": return HookEventType.preToolUse.rawValue
        case "tool.execute.after": return HookEventType.postToolUse.rawValue
        case "question.asked", "permission.asked": return HookEventType.permissionRequest.rawValue
        case "question.replied", "permission.replied": return HookEventType.permissionResult.rawValue
        // OpenCode 1.18.18 can remain busy after Escape dismisses a question.
        // Normalize the explicit rejection to an interrupt so Masko never
        // leaves the session or mascot stuck in a running state.
        case "question.rejected": return HookEventType.interrupt.rawValue
        default: return nil
        }
    }

    private static func normalizedToolName(_ request: OpenCodeEventRequest) -> String? {
        if request.event?.hasPrefix("question.") == true { return "AskUserQuestion" }
        if request.event?.hasPrefix("permission.") == true { return request.toolName ?? "OpenCodePermission" }
        return request.toolName.map(mcpToolName(_:))
    }

    /// OpenCode names an MCP tool `server_tool`; its own tools never hold an
    /// underscore. Rewritten to `mcp__server__tool`, the name other agents use.
    static func mcpToolName(_ name: String) -> String {
        guard !name.hasPrefix("mcp__"),
              let underscore = name.firstIndex(of: "_"),
              underscore != name.startIndex,
              name.index(after: underscore) != name.endIndex else { return name }
        return "mcp__\(name[..<underscore])__\(name[name.index(after: underscore)...])"
    }

    private static func defaultTitle(_ request: OpenCodeEventRequest) -> String? {
        if request.event == "question.asked" { return "OpenCode question" }
        if request.event == "permission.asked" { return "OpenCode permission" }
        return nil
    }
}
