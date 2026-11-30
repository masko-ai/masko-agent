import Foundation
import Network

final class HermesQuestionTransport: ResponseTransport {
    let capabilities: Set<ResponseCapability> = [.textInput, .updatedInput]

    private let held: HeldHTTPConnection
    private let question: String
    private let reply = ReplyOnce()

    init(connection: NWConnection, question: String) {
        self.held = HeldHTTPConnection(connection: connection)
        self.question = question
        // Watched from the start, so every party that registers later hears
        // the agent hang up.
        held.monitorClose { [weak reply] in reply?.closeFromRemote(onMainQueue: true) }
    }

    var isAlive: Bool { reply.isAlive }

    /// A question has no allow or deny: either one (Allow All on a mixed
    /// stack of cards) closes it, so the plugin never waits on a card that
    /// is gone (invariant I01).
    func sendDecision(_ decision: PermissionDecision) {
        cancel()
    }

    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {
        guard let answer = Self.answer(from: updatedInput, question: question) else {
            cancel()
            return
        }
        guard reply.resolve() else { return }
        held.sendJSON(["status": "answered", "answer": answer])
    }

    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {
        cancel()
    }

    func cancel() {
        guard reply.resolve() else { return }
        held.connection.cancel()
    }

    func closeFromSource() {
        reply.closeFromRemote(onMainQueue: true)
        held.connection.cancel()
    }

    func onRemoteClose(_ handler: @escaping () -> Void) {
        reply.onRemoteClose(handler)
    }

    /// Runs `handler` once the question is over: answered, dismissed or
    /// closed by the agent.
    func onEnd(_ handler: @escaping () -> Void) {
        reply.onEnd(handler)
    }

    static func answer(from updatedInput: [String: Any], question: String) -> String? {
        let answers = updatedInput["answers"] as? [String: String]
        // One question per card: its only answer counts whatever its key.
        let answer = (answers?[question] ?? (answers?.count == 1 ? answers?.values.first : nil))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return answer?.isEmpty == false ? answer : nil
    }
}

/// Local HTTP bridge for Hermes Agent events and blocking clarify requests.
///
/// Hermes exposes useful telemetry through observer/plugin hooks such as
/// `pre_tool_call` and `pre_approval_request`. This connector accepts those
/// events through `POST /v1/hermes/events` and normalizes them into Masko's
/// agent event model. The bundled plugin also uses Hermes' official tool
/// middleware to hold `clarify` calls on `POST /v1/hermes/interactions` while
/// Masko presents the question. If that bridge is unavailable, the plugin
/// calls through to Hermes' native question UI.
@MainActor
final class HermesSource: AgentEventConnector, InteractionConnector {
    let id = "hermes"

    var onEvent: ((AgentEvent) -> Void)?
    var onInteraction: ((ConnectorInteraction) async -> Void)?

    private weak var localServer: LocalServer?
    private var recentEventKeys: [String: Date] = [:]
    private var questionTransports: [String: HermesQuestionTransport] = [:]
    /// Questions Hermes asks in its own UI, keyed by Hermes's request id.
    private var nativeQuestionTransports: [String: TerminalFallbackTransport] = [:]
    private let dedupTTL: TimeInterval = 2

    /// The open question ids, for the invariant tests.
    var openQuestionIDsForTesting: Set<String> { Set(questionTransports.keys) }

    init(localServer: LocalServer? = nil) {
        self.localServer = localServer
    }

    func start() throws {
        NSLog("[masko-agent] HermesSource starting")
        localServer?.onHermesEventReceived = { [weak self] request in
            self?.handle(request)
        }
        localServer?.onHermesInteractionReceived = { [weak self] request, connection in
            self?.handleInteraction(request, connection: connection)
        }
    }

    func stop() {
        NSLog("[masko-agent] HermesSource stopping")
        localServer?.onHermesEventReceived = nil
        localServer?.onHermesInteractionReceived = nil
        questionTransports.values.forEach { $0.closeFromSource() }
        questionTransports.removeAll()
        nativeQuestionTransports.values.forEach { $0.cancel() }
        nativeQuestionTransports.removeAll()
        recentEventKeys.removeAll()
    }

    func handle(_ request: HermesEventRequest) {
        if handleNativeQuestion(request) { return }
        // The plugin stopped waiting (Ctrl+C in Hermes, or no answer in
        // time): its card on this Mac goes away.
        if (request.event ?? request.hookEventName) == "masko_interaction_cancelled" {
            if let key = request.payload?["request_id"]?.value as? String {
                questionTransports.removeValue(forKey: key)?.closeFromSource()
            }
            return
        }
        guard let event = HermesEventMapper.agentEvent(from: request) else { return }
        guard shouldEmit(event) else { return }

        onEvent?(event)
    }

    func handleInteraction(_ request: HermesInteractionRequest, connection: NWConnection) {
        guard request.kind == .clarify else {
            connection.cancel()
            return
        }
        let question = request.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else {
            connection.cancel()
            return
        }

        let key = request.requestId?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty ?? UUID().uuidString
        let transport = HermesQuestionTransport(connection: connection, question: question)
        questionTransports[key]?.closeFromSource()
        questionTransports[key] = transport
        // The map holds only unanswered questions (invariant I27). The end of
        // a replaced question arrives later and must not drop its successor.
        transport.onEnd { [weak self, weak transport] in
            guard let self, let transport, self.questionTransports[key] === transport else { return }
            self.questionTransports.removeValue(forKey: key)
        }

        let options = request.choices.map { choice in
            ["label": choice]
        }
        let questions: [[String: Any]] = [[
            "question": question,
            "header": "Hermes",
            "options": options,
            "multiSelect": false,
        ]]
        let interaction = ConnectorInteraction(
            sourceId: id,
            request: InteractionRequest(
                id: UUID(),
                sessionId: request.sessionId,
                toolName: "AskUserQuestion",
                toolInput: ["questions": AnyCodable(questions)],
                toolUseId: key,
                projectDir: request.cwd,
                source: "hermes",
                assistantDisplayName: "Hermes"
            ),
            transport: transport
        )
        guard let onInteraction else {
            transport.cancel()
            return
        }
        Task {
            await onInteraction(interaction)
        }
    }

    /// Hermes 0.23 asks clarify questions in its own UI and lets plugins only
    /// watch them. The card shows the question with "Answer in Hermes" and
    /// closes when Hermes reports it answered, skipped or cancelled.
    /// Returns true when the request was one of these two hooks.
    func handleNativeQuestion(_ request: HermesEventRequest) -> Bool {
        let name = (request.event ?? request.hookEventName)?.lowercased()
        guard name == "on_human_input_request" || name == "on_human_input_resolved" else { return false }
        guard request.payload?["kind"]?.value as? String == "clarify",
              let key = request.payload?["request_id"]?.value as? String, !key.isEmpty else { return true }

        if name == "on_human_input_resolved" {
            nativeQuestionTransports.removeValue(forKey: key)?.cancel()
            return true
        }
        let prompt = request.message ?? (request.payload?["prompt"]?.value as? String) ?? ""
        let questions: [[String: Any]] = prompt
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { ["question": $0, "header": "Hermes", "options": [] as [Any], "multiSelect": false] }
        guard !questions.isEmpty, nativeQuestionTransports[key] == nil else { return true }

        // Answering happens in Hermes, which may be on another computer, so
        // the card's button only closes it. Hermes resolves it either way.
        let transport = TerminalFallbackTransport(
            event: AgentEvent(hookEventName: HookEventType.notification.rawValue, source: "hermes"),
            maxLifetime: 30 * 60
        )
        nativeQuestionTransports[key] = transport
        transport.onRemoteClose { [weak self] in
            self?.nativeQuestionTransports.removeValue(forKey: key)
        }
        present(
            InteractionRequest(
                id: UUID(),
                sessionId: request.sessionId,
                toolName: "AskUserQuestion",
                toolInput: ["questions": AnyCodable(questions)],
                toolUseId: key,
                projectDir: request.cwd,
                source: "hermes",
                assistantDisplayName: "Hermes"
            ),
            transport: transport
        )
        return true
    }

    private func shouldEmit(_ event: AgentEvent) -> Bool {
        guard let key = dedupKey(for: event) else { return true }
        let now = Date()
        recentEventKeys = recentEventKeys.filter { now.timeIntervalSince($0.value) <= dedupTTL }
        if let seenAt = recentEventKeys[key],
           now.timeIntervalSince(seenAt) <= dedupTTL {
            return false
        }
        recentEventKeys[key] = now
        return true
    }

    private func dedupKey(for event: AgentEvent) -> String? {
        guard let sessionId = event.sessionId, !sessionId.isEmpty else { return nil }
        if let toolUseId = event.toolUseId, !toolUseId.isEmpty {
            return "\(event.hookEventName)|\(sessionId)|\(toolUseId)"
        }
        if let taskId = event.taskId, !taskId.isEmpty {
            return "\(event.hookEventName)|\(sessionId)|\(taskId)"
        }
        switch event.eventType {
        case .sessionStart, .sessionEnd:
            return "\(event.hookEventName)|\(sessionId)|\(event.cwd ?? "")"
        default:
            return nil
        }
    }
}

struct HermesInteractionRequest: Codable {
    enum Kind: String, Codable {
        case clarify
    }

    let kind: Kind
    let requestId: String?
    let sessionId: String?
    let cwd: String?
    let question: String
    let choices: [String]

    enum CodingKeys: String, CodingKey {
        case kind
        case requestId = "request_id"
        case sessionId = "session_id"
        case cwd
        case question
        case choices
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}

struct HermesEventRequest: Codable {
    let event: String?
    let hookEventName: String?
    let sessionId: String?
    let cwd: String?
    let toolName: String?
    let toolInput: [String: AnyCodable]?
    let toolResponse: [String: AnyCodable]?
    let toolUseId: String?
    let message: String?
    let title: String?
    let notificationType: String?
    let reason: String?
    let status: String?
    let model: String?
    let agentId: String?
    let agentType: String?
    let taskId: String?
    let taskSubject: String?
    let inputTokens: Int?
    let outputTokens: Int?
    let cacheCreationInputTokens: Int?
    let cacheReadInputTokens: Int?
    /// The name Hermes gave the conversation, sent by the plugin.
    let sessionTitle: String?
    let payload: [String: AnyCodable]?

    enum CodingKeys: String, CodingKey {
        case event
        case hookEventName = "hook_event_name"
        case sessionId = "session_id"
        case cwd
        case toolName = "tool_name"
        case toolInput = "tool_input"
        case toolResponse = "tool_response"
        case toolUseId = "tool_use_id"
        case message
        case title
        case notificationType = "notification_type"
        case reason
        case status
        case model
        case agentId = "agent_id"
        case agentType = "agent_type"
        case taskId = "task_id"
        case taskSubject = "task_subject"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cacheCreationInputTokens = "cache_creation_input_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens"
        case sessionTitle = "session_title"
        case payload
    }

    init(
        event: String? = nil,
        hookEventName: String? = nil,
        sessionId: String? = nil,
        cwd: String? = nil,
        toolName: String? = nil,
        toolInput: [String: AnyCodable]? = nil,
        toolResponse: [String: AnyCodable]? = nil,
        toolUseId: String? = nil,
        message: String? = nil,
        title: String? = nil,
        notificationType: String? = nil,
        reason: String? = nil,
        status: String? = nil,
        model: String? = nil,
        agentId: String? = nil,
        agentType: String? = nil,
        taskId: String? = nil,
        taskSubject: String? = nil,
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        cacheCreationInputTokens: Int? = nil,
        cacheReadInputTokens: Int? = nil,
        sessionTitle: String? = nil,
        payload: [String: AnyCodable]? = nil
    ) {
        self.event = event
        self.hookEventName = hookEventName
        self.sessionId = sessionId
        self.cwd = cwd
        self.toolName = toolName
        self.toolInput = toolInput
        self.toolResponse = toolResponse
        self.toolUseId = toolUseId
        self.message = message
        self.title = title
        self.notificationType = notificationType
        self.reason = reason
        self.status = status
        self.model = model
        self.agentId = agentId
        self.agentType = agentType
        self.taskId = taskId
        self.taskSubject = taskSubject
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationInputTokens = cacheCreationInputTokens
        self.cacheReadInputTokens = cacheReadInputTokens
        self.sessionTitle = sessionTitle
        self.payload = payload
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let payload = try container.decodeIfPresent([String: AnyCodable].self, forKey: .payload)

        self.event = try container.decodeIfPresent(String.self, forKey: .event)
        self.hookEventName = try container.decodeIfPresent(String.self, forKey: .hookEventName)
        self.sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId)
            ?? payload?.string("session_id")
            ?? payload?.string("session_key")
        self.cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
            ?? payload?.string("cwd")
            ?? payload?.string("working_directory")
        self.toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
            ?? payload?.string("tool_name")
            ?? payload?.string("tool")
            ?? payload?.string("name")

        self.toolInput = try container.decodeIfPresent([String: AnyCodable].self, forKey: .toolInput)
            ?? payload?.object("tool_input")
            ?? payload?.object("args")

        // Hermes tool results can be a plain string, which the flexible decode
        // wraps as {output: ...} instead of failing the whole event.
        self.toolResponse = AgentEvent.decodeFlexibleObject(
            from: container,
            forKey: .toolResponse,
            scalarKey: "output"
        )
            ?? payload?.object("tool_response")
            ?? payload?.object("result")
            ?? payload?.wrapped("output", as: "output")
            ?? payload?.wrapped("error", as: "error")
        self.toolUseId = try container.decodeIfPresent(String.self, forKey: .toolUseId)
            ?? payload?.string("tool_use_id")
            ?? payload?.string("request_id")
            ?? payload?.string("call_id")
        self.message = try container.decodeIfPresent(String.self, forKey: .message)
            ?? payload?.string("message")
            ?? payload?.string("text")
            ?? payload?.string("description")
        self.title = try container.decodeIfPresent(String.self, forKey: .title)
            ?? payload?.string("title")
        self.notificationType = try container.decodeIfPresent(String.self, forKey: .notificationType)
            ?? payload?.string("notification_type")
        self.reason = try container.decodeIfPresent(String.self, forKey: .reason)
            ?? payload?.string("reason")
        self.status = try container.decodeIfPresent(String.self, forKey: .status)
            ?? payload?.string("status")
        self.model = try container.decodeIfPresent(String.self, forKey: .model)
            ?? payload?.string("model")
        self.agentId = try container.decodeIfPresent(String.self, forKey: .agentId)
            ?? payload?.string("agent_id")
        self.agentType = try container.decodeIfPresent(String.self, forKey: .agentType)
            ?? payload?.string("agent_type")
        self.taskId = try container.decodeIfPresent(String.self, forKey: .taskId)
            ?? payload?.string("task_id")
            ?? payload?.string("run_id")
        self.taskSubject = try container.decodeIfPresent(String.self, forKey: .taskSubject)
            ?? payload?.string("task_subject")
            ?? payload?.string("subject")
        self.inputTokens = try container.decodeIfPresent(Int.self, forKey: .inputTokens)
            ?? payload?.int("input_tokens")
        self.outputTokens = try container.decodeIfPresent(Int.self, forKey: .outputTokens)
            ?? payload?.int("output_tokens")
        self.cacheCreationInputTokens = try container.decodeIfPresent(Int.self, forKey: .cacheCreationInputTokens)
            ?? payload?.int("cache_creation_input_tokens")
        self.cacheReadInputTokens = try container.decodeIfPresent(Int.self, forKey: .cacheReadInputTokens)
            ?? payload?.int("cache_read_input_tokens")
        self.sessionTitle = try? container.decodeIfPresent(String.self, forKey: .sessionTitle)
        self.payload = payload
    }
}

enum HermesEventMapper {
    static func agentEvent(from request: HermesEventRequest) -> AgentEvent? {
        let eventName = request.event ?? request.hookEventName
        guard let hookEventName = normalizedHookName(eventName, request: request) else { return nil }
        let isApproval = isApprovalRequest(eventName)
        let payload = request.payload ?? [:]
        let toolInput = mergedToolInput(request: request, payload: payload, isApproval: isApproval)
        let title = request.title ?? defaultTitle(isApproval: isApproval)
        let message = request.message
            ?? payload.string("question")
            ?? payload.string("description")
            ?? payload.string("command")
            ?? payload.string("message")

        return AgentEvent(
            hookEventName: hookEventName,
            sessionId: request.sessionId ?? request.taskId,
            cwd: request.cwd,
            transcriptPath: payload.string("transcript_path"),
            toolName: toolName(request: request, isApproval: isApproval),
            toolInput: toolInput.isEmpty ? request.toolInput : toolInput,
            toolResponse: request.toolResponse,
            toolUseId: request.toolUseId,
            message: message,
            title: title,
            notificationType: request.notificationType,
            source: "hermes",
            reason: request.reason,
            status: request.status ?? payload.string("status"),
            model: request.model,
            lastAssistantMessage: payload.string("last_assistant_message"),
            agentId: request.agentId,
            agentType: request.agentType,
            taskId: request.taskId,
            taskSubject: request.taskSubject,
            sessionTitle: request.sessionTitle,
            inputTokens: request.inputTokens,
            outputTokens: request.outputTokens,
            cacheCreationInputTokens: request.cacheCreationInputTokens,
            cacheReadInputTokens: request.cacheReadInputTokens
        )
    }

    /// Maps the 15 hook names the bundled plugin registers (HOOKS in
    /// Resources/HermesPlugin/masko/__init__.py). Anything else passes through.
    private static func normalizedHookName(_ name: String?, request: HermesEventRequest) -> String? {
        guard let name else { return request.hookEventName }
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch value {
        case "on_session_start":
            return HookEventType.sessionStart.rawValue
        case "on_session_end", "on_session_finalize", "on_session_reset":
            return HookEventType.sessionEnd.rawValue
        // pre/post_llm_call bracket a whole turn. pre/post_api_request fire
        // around every model request inside it, so they must not start or end
        // the turn (that made the mascot celebrate after the first request).
        case "pre_llm_call":
            return HookEventType.userPromptSubmit.rawValue
        case "post_llm_call":
            return HookEventType.stop.rawValue
        case "pre_api_request", "post_api_request":
            return HookEventType.notification.rawValue
        case "pre_tool_call":
            return HookEventType.preToolUse.rawValue
        case "post_tool_call":
            if isFailureStatus(request.status) || request.payload?.string("error") != nil {
                return HookEventType.postToolUseFailure.rawValue
            }
            return HookEventType.postToolUse.rawValue
        case "pre_approval_request":
            return HookEventType.permissionRequest.rawValue
        case "post_approval_response":
            return HookEventType.notification.rawValue
        case "subagent_start":
            return HookEventType.subagentStart.rawValue
        case "subagent_stop":
            return HookEventType.subagentStop.rawValue
        case "api_request_error":
            return HookEventType.stopFailure.rawValue
        default:
            return request.hookEventName ?? name
        }
    }

    private static func mergedToolInput(
        request: HermesEventRequest,
        payload: [String: AnyCodable],
        isApproval: Bool
    ) -> [String: AnyCodable] {
        var input = request.toolInput ?? [:]
        for (key, value) in payload.object("args") ?? [:] where input[key] == nil {
            input[key] = value
        }
        for key in ["command", "description", "pattern_key", "pattern_keys", "surface", "question", "prompt"] {
            if input[key] == nil, let value = payload[key] {
                input[key] = value
            }
        }
        if isApproval, input["command"] == nil, let message = request.message {
            input["command"] = AnyCodable(message)
        }
        return input
    }

    private static func toolName(request: HermesEventRequest, isApproval: Bool) -> String? {
        if isApproval { return "HermesApproval" }
        return request.toolName
    }

    private static func defaultTitle(isApproval: Bool) -> String? {
        if isApproval { return "Hermes approval" }
        return nil
    }

    private static func isApprovalRequest(_ name: String?) -> Bool {
        name?.lowercased() == "pre_approval_request"
    }

    private static func isFailureStatus(_ status: String?) -> Bool {
        guard let status = status?.lowercased() else { return false }
        return ["error", "failed", "failure", "cancelled", "canceled"].contains(status)
    }
}

private extension Dictionary where Key == String, Value == AnyCodable {
    func string(_ key: String) -> String? {
        self[key]?.value as? String
    }

    func int(_ key: String) -> Int? {
        if let int = self[key]?.value as? Int { return int }
        if let double = self[key]?.value as? Double { return Int(double) }
        if let string = self[key]?.value as? String { return Int(string) }
        return nil
    }

    func object(_ key: String) -> [String: AnyCodable]? {
        if let object = self[key]?.value as? [String: Any] {
            return object.mapValues { AnyCodable($0) }
        }
        return self[key]?.value as? [String: AnyCodable]
    }

    func wrapped(_ key: String, as wrappedKey: String) -> [String: AnyCodable]? {
        guard let value = self[key] else { return nil }
        return [wrappedKey: value]
    }
}
