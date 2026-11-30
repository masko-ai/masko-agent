import Foundation
import Network

/// What the three Grok ACP transports share: one reply the bridge can close.
private protocol GrokACPReplyingTransport: SourceClosableTransport {
    var reply: ReplyOnce { get }
}

extension GrokACPReplyingTransport {
    var isAlive: Bool { reply.isAlive }

    func onRemoteClose(_ handler: @escaping () -> Void) {
        reply.onRemoteClose(handler)
    }

    /// The bridge saw the request end (answered in Grok, or replaced).
    func closeFromSource() {
        reply.closeFromRemote()
    }
}

final class GrokACPQuestionTransport: GrokACPReplyingTransport {
    let capabilities: Set<ResponseCapability> = [.textInput, .updatedInput]

    private let bridge: GrokACPBridge
    private let requestID: GrokACPRequestID
    private let questions: [[String: Any]]
    fileprivate let reply = ReplyOnce()

    init(
        bridge: GrokACPBridge,
        requestID: GrokACPRequestID,
        questions: [[String: Any]]
    ) {
        self.bridge = bridge
        self.requestID = requestID
        self.questions = questions
    }

    func sendDecision(_ decision: PermissionDecision) {
        if decision == .deny {
            cancel()
        }
    }

    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {
        guard reply.resolve() else { return }
        let rawAnswers = updatedInput["answers"] as? [String: String] ?? [:]
        let result = Self.acceptedResult(questions: questions, rawAnswers: rawAnswers)
        Task { await bridge.respond(to: requestID, result: result) }
    }

    static func acceptedResult(
        questions: [[String: Any]],
        rawAnswers: [String: String]
    ) -> [String: Any] {
        var answers: [String: [String]] = [:]
        var annotations: [String: [String: String]] = [:]

        for question in questions {
            guard let text = question["question"] as? String,
                  let answer = rawAnswers[text],
                  !answer.isEmpty else { continue }
            let optionLabels = (question["options"] as? [[String: Any]] ?? [])
                .compactMap { $0["label"] as? String }
            let isMultiSelect = question["multiSelect"] as? Bool ?? false
            let selected = isMultiSelect
                ? pickedLabels(in: answer, options: optionLabels) ?? []
                : (optionLabels.contains(answer) ? [answer] : [])

            if selected.isEmpty {
                answers[text] = ["Other"]
                annotations[text] = ["notes": answer]
            } else {
                answers[text] = selected
            }
        }

        var result: [String: Any] = [
            "outcome": "accepted",
            "answers": answers,
        ]
        if !annotations.isEmpty {
            result["annotations"] = annotations
        }
        return result
    }

    /// The option labels a multi-select answer joined with ", ", read back
    /// against the labels themselves so a label holding ", " ("Yes, proceed")
    /// stays one pick. Nil when the text is not made of option labels only.
    static func pickedLabels(in answer: String, options: [String]) -> [String]? {
        if answer.isEmpty { return [] }
        // Longest labels first, so "Yes, proceed" wins over "Yes".
        for label in options.sorted(by: { $0.count > $1.count }) where answer.hasPrefix(label) {
            let rest = answer.dropFirst(label.count)
            if rest.isEmpty { return [label] }
            guard rest.hasPrefix(", "), let tail = pickedLabels(in: String(rest.dropFirst(2)), options: options) else {
                continue
            }
            return [label] + tail
        }
        return nil
    }

    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {
        sendDecision(.allow)
    }

    func cancel() {
        guard reply.resolve() else { return }
        Task {
            await bridge.respond(
                to: requestID,
                result: ["outcome": "cancelled"]
            )
        }
    }
}

final class GrokACPPermissionTransport: GrokACPReplyingTransport {
    let capabilities: Set<ResponseCapability> = [.permissionResponse, .updatedPermissions]

    private let bridge: GrokACPBridge
    private let requestID: GrokACPRequestID
    private let options: [[String: Any]]
    fileprivate let reply = ReplyOnce()

    init(
        bridge: GrokACPBridge,
        requestID: GrokACPRequestID,
        options: [[String: Any]]
    ) {
        self.bridge = bridge
        self.requestID = requestID
        self.options = options
    }

    func sendDecision(_ decision: PermissionDecision) {
        resolve(with: Self.result(options: options, decision: decision))
    }

    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {
        sendDecision(.allow)
    }

    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {
        resolve(with: Self.result(options: options, decision: .allow, preferPersistent: true))
    }

    func cancel() {
        resolve(with: ["outcome": ["outcome": "cancelled"]])
    }

    static func result(
        options: [[String: Any]],
        decision: PermissionDecision,
        preferPersistent: Bool = false
    ) -> [String: Any] {
        let preferredKinds: [String]
        switch decision {
        case .allow:
            preferredKinds = preferPersistent
                ? ["allow_always", "allow_once"]
                : ["allow_once", "allow_always"]
        case .deny:
            preferredKinds = ["reject_once", "reject_always"]
        }

        let selected = preferredKinds.lazy.compactMap { preferredKind in
            options.first { ($0["kind"] as? String) == preferredKind }
        }.first ?? options.first { option in
            guard let kind = option["kind"] as? String else { return false }
            return decision == .allow
                ? kind.hasPrefix("allow_")
                : kind.hasPrefix("reject_")
        }

        guard let optionID = selected?["optionId"] as? String else {
            return ["outcome": ["outcome": "cancelled"]]
        }
        return [
            "outcome": [
                "outcome": "selected",
                "optionId": optionID,
            ],
        ]
    }

    private func resolve(with result: [String: Any]) {
        guard reply.resolve() else { return }
        Task { await bridge.respond(to: requestID, result: result) }
    }
}

final class GrokACPPlanTransport: GrokACPReplyingTransport {
    let capabilities: Set<ResponseCapability> = [.permissionResponse, .updatedInput]

    private let bridge: GrokACPBridge
    private let requestID: GrokACPRequestID
    fileprivate let reply = ReplyOnce()

    init(bridge: GrokACPBridge, requestID: GrokACPRequestID) {
        self.bridge = bridge
        self.requestID = requestID
    }

    func sendDecision(_ decision: PermissionDecision) {
        resolve(with: Self.result(decision: decision))
    }

    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {
        let feedback = (updatedInput["userFeedback"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        resolve(with: Self.result(decision: .deny, feedback: feedback))
    }

    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {
        sendDecision(.allow)
    }

    func cancel() {
        resolve(with: ["outcome": "abandoned"])
    }

    static func result(
        decision: PermissionDecision,
        feedback: String? = nil
    ) -> [String: Any] {
        if decision == .allow {
            return ["outcome": "approved"]
        }
        var result: [String: Any] = ["outcome": "cancelled"]
        if let feedback, !feedback.isEmpty {
            result["feedback"] = feedback
        }
        return result
    }

    private func resolve(with result: [String: Any]) {
        guard reply.resolve() else { return }
        Task { await bridge.respond(to: requestID, result: result) }
    }
}

/// Grok Build connector backed by hooks for lifecycle events and the public
/// shared-leader ACP bridge for direct questions and approval responses.
@MainActor
final class GrokBuildSource: LocalHookConnector {
    let id = "grok-build-hooks"

    var onEvent: ((AgentEvent) -> Void)?
    var onInteraction: ((ConnectorInteraction) async -> Void)?

    private let bridge: GrokACPBridge
    private let terminalFocusChannel: TerminalFocusChannel
    private var sessionDirectories: [String: String] = [:]
    private var transports: [String: any SourceClosableTransport] = [:]
    private var fallbackTasks: [String: Task<Void, Never>] = [:]

    init(
        bridge: GrokACPBridge = GrokACPBridge(),
        terminalFocusChannel: TerminalFocusChannel? = nil
    ) {
        self.bridge = bridge
        self.terminalFocusChannel = terminalFocusChannel
            ?? TerminalFocusChannel(sessionReader: EmptyControlSessionReader())
    }

    func start() throws {
        Task { [weak self, bridge] in
            await bridge.setHandlers(
                interaction: { [weak self] interaction in
                    self?.handleACPInteraction(interaction)
                },
                resolution: { [weak self] toolCallID in
                    self?.resolveFromRemote(toolCallID: toolCallID)
                }
            )
            do {
                try await bridge.start()
            } catch {
                print("[masko-agent] Grok ACP bridge unavailable: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        for task in fallbackTasks.values {
            task.cancel()
        }
        fallbackTasks.removeAll()
        for transport in transports.values {
            transport.closeFromSource()
        }
        transports.removeAll()
        sessionDirectories.removeAll()
        Task { await bridge.stop() }
    }

    func isAvailable() -> Bool {
        GrokACPBridge.resolveExecutable() != nil
    }

    func acceptsHook(_ event: AgentEvent) -> Bool {
        event.assistantClientKind == .grokBuild
    }

    func handleHookEvent(_ event: AgentEvent) {
        onEvent?(event)
        subscribeToSession(from: event)

        guard event.eventType == .preToolUse,
              ["AskUserQuestion", "ask_user_question"].contains(event.toolName ?? "") else {
            return
        }

        guard let toolCallID = event.toolUseId else {
            presentTerminalFallback(for: event, focus: terminalFocusChannel, maxLifetime: 30 * 60)
            return
        }

        // Give the shared leader a moment to deliver the answerable ACP
        // request. If it does not arrive, fall back to a terminal handoff.
        fallbackTasks[toolCallID]?.cancel()
        fallbackTasks[toolCallID] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled,
                  let self,
                  self.transports[toolCallID] == nil else { return }
            self.fallbackTasks.removeValue(forKey: toolCallID)
            self.presentTerminalFallback(for: event, focus: self.terminalFocusChannel, maxLifetime: 30 * 60)
        }
    }

    func handleHookPermission(event: AgentEvent, connection: NWConnection) {
        onEvent?(event)
        subscribeToSession(from: event)
        presentHeldHook(event, connection: connection, capabilities: HookConnectionTransport.nativePromptCapabilities)
    }

    private func subscribeToSession(from event: AgentEvent) {
        guard let sessionID = event.sessionId, !sessionID.isEmpty else { return }
        if let cwd = event.cwd, !cwd.isEmpty {
            sessionDirectories[sessionID] = cwd
        }
        Task { [bridge] in
            do {
                try await bridge.subscribe(sessionID: sessionID, cwd: event.cwd)
            } catch {
                print("[masko-agent] Could not subscribe to Grok session \(sessionID): \(error.localizedDescription)")
            }
        }
    }

    private func handleACPInteraction(_ interaction: GrokACPIncomingInteraction) {
        switch interaction.method {
        case "x.ai/ask_user_question":
            handleACPQuestion(interaction)
        case "session/request_permission":
            handleACPPermission(interaction)
        case "x.ai/exit_plan_mode":
            handleACPPlan(interaction)
        default:
            break
        }
    }

    private func handleACPQuestion(_ interaction: GrokACPIncomingInteraction) {
        guard let sessionID = interaction.params["sessionId"] as? String,
              let toolCallID = interaction.params["toolCallId"] as? String,
              let questions = interaction.params["questions"] as? [[String: Any]],
              !questions.isEmpty else { return }

        var normalizedQuestions = questions
        for index in normalizedQuestions.indices where normalizedQuestions[index]["multiSelect"] == nil {
            normalizedQuestions[index]["multiSelect"] = false
        }
        let transport = GrokACPQuestionTransport(
            bridge: bridge,
            requestID: interaction.requestID,
            questions: normalizedQuestions
        )
        let cwd = sessionDirectories[sessionID]
        let request = InteractionRequest(
            id: UUID(),
            sessionId: sessionID,
            toolName: "AskUserQuestion",
            toolInput: ["questions": AnyCodable(normalizedQuestions)],
            toolUseId: toolCallID,
            projectDir: cwd,
            projectName: cwd.map { URL(fileURLWithPath: $0).lastPathComponent },
            source: "grok-build",
            assistantDisplayName: "Grok Build"
        )
        publish(
            request: request,
            transport: transport,
            toolCallID: toolCallID
        )
    }

    private func handleACPPermission(_ interaction: GrokACPIncomingInteraction) {
        guard let sessionID = interaction.params["sessionId"] as? String,
              let toolCall = interaction.params["toolCall"] as? [String: Any],
              let toolCallID = toolCall["toolCallId"] as? String,
              let options = interaction.params["options"] as? [[String: Any]],
              !options.isEmpty else { return }

        let title = toolCall["title"] as? String
        let kind = toolCall["kind"] as? String
        let rawInput = toolCall["rawInput"]
        let input: [String: AnyCodable]?
        if let dictionary = rawInput as? [String: Any] {
            input = dictionary.mapValues(AnyCodable.init)
        } else if let rawInput {
            input = ["input": AnyCodable(rawInput)]
        } else {
            input = nil
        }
        let transport = GrokACPPermissionTransport(
            bridge: bridge,
            requestID: interaction.requestID,
            options: options
        )
        let cwd = sessionDirectories[sessionID]
        let permissionSuggestions: [AnyCodable]?
        if options.contains(where: { ($0["kind"] as? String) == "allow_always" }) {
            permissionSuggestions = [AnyCodable([
                "type": "addRules",
                "destination": "session",
                "behavior": "allow",
                "rules": [[
                    "toolName": title ?? kind ?? "tool",
                    "ruleContent": "",
                ]],
            ])]
        } else {
            permissionSuggestions = nil
        }
        let request = InteractionRequest(
            id: UUID(),
            sessionId: sessionID,
            toolName: title ?? kind ?? "Tool",
            toolInput: input,
            toolUseId: toolCallID,
            permissionSuggestions: permissionSuggestions,
            projectDir: cwd,
            projectName: cwd.map { URL(fileURLWithPath: $0).lastPathComponent },
            source: "grok-build",
            title: "Permission Required",
            message: title,
            assistantDisplayName: "Grok Build"
        )
        publish(request: request, transport: transport, toolCallID: toolCallID)
    }

    private func handleACPPlan(_ interaction: GrokACPIncomingInteraction) {
        guard let sessionID = interaction.params["sessionId"] as? String,
              let toolCallID = interaction.params["toolCallId"] as? String else { return }

        let planContent = interaction.params["planContent"] as? String
        let transport = GrokACPPlanTransport(
            bridge: bridge,
            requestID: interaction.requestID
        )
        let cwd = sessionDirectories[sessionID]
        let request = InteractionRequest(
            id: UUID(),
            sessionId: sessionID,
            toolName: "ExitPlanMode",
            toolInput: planContent.map { ["planContent": AnyCodable($0)] },
            toolUseId: toolCallID,
            projectDir: cwd,
            projectName: cwd.map { URL(fileURLWithPath: $0).lastPathComponent },
            source: "grok-build",
            title: "Plan Ready",
            message: "Grok Build is ready to proceed with its plan.",
            assistantDisplayName: "Grok Build"
        )
        publish(request: request, transport: transport, toolCallID: toolCallID)
    }

    private func publish(
        request: InteractionRequest,
        transport: any SourceClosableTransport,
        toolCallID: String
    ) {
        fallbackTasks.removeValue(forKey: toolCallID)?.cancel()
        transports[toolCallID]?.closeFromSource()
        transports[toolCallID] = transport
        present(request, transport: transport)
    }

    private func resolveFromRemote(toolCallID: String) {
        fallbackTasks.removeValue(forKey: toolCallID)?.cancel()
        transports.removeValue(forKey: toolCallID)?.closeFromSource()
    }
}
