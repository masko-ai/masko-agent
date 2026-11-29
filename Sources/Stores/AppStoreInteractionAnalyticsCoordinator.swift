import Foundation

@MainActor
protocol InteractionAnalyticsObserving: AnyObject {
    var onInteraction: ((InteractionSubmission) -> Void)? { get set }
}

extension EventBus: InteractionAnalyticsObserving {}

@MainActor
protocol InteractionResolutionAnalyticsObserving: AnyObject {
    @discardableResult
    func onResolved(
        _ handler: @escaping (InteractionResolution, ResolutionOutcome) -> Void
    ) -> ControlInteractionLifecycleEvents.Token
    func removeLifecycleHandler(_ token: ControlInteractionLifecycleEvents.Token)
}

extension ControlInteractionSurface: InteractionResolutionAnalyticsObserving {}

/// Sends `desktop_permission_*`. A request's shown, answered, timed-out and
/// dismissed events share its `interaction_id`; the answer's origin comes
/// from `ControlResponseOrigin` and the way it ended from
/// `InteractionEnding`, both read while the resolution is reported, after
/// the answer reached the agent.
@MainActor
final class AppStoreInteractionAnalyticsCoordinator {
    typealias Track = (AnalyticsEvent, [String: Any]) -> Void

    private let interactionObserver: any InteractionAnalyticsObserving
    private let resolutionObserver: any InteractionResolutionAnalyticsObserving
    private let now: () -> Date
    private let track: Track
    private var resolutionToken: ControlInteractionLifecycleEvents.Token?

    init(
        interactionObserver: any InteractionAnalyticsObserving,
        resolutionObserver: any InteractionResolutionAnalyticsObserving,
        now: @escaping () -> Date = Date.init,
        track: @escaping Track = { event, properties in
            AnalyticsService.shared.track(event, properties: properties)
        }
    ) {
        self.interactionObserver = interactionObserver
        self.resolutionObserver = resolutionObserver
        self.now = now
        self.track = track
    }

    func install() {
        interactionObserver.onInteraction = { [weak self] interaction in
            self?.trackPermissionShown(interaction)
        }

        resolutionToken = resolutionObserver.onResolved { [weak self] resolution, outcome in
            self?.trackResolution(resolution: resolution, outcome: outcome)
        }
    }

    func stop() {
        interactionObserver.onInteraction = nil
        if let resolutionToken {
            resolutionObserver.removeLifecycleHandler(resolutionToken)
            self.resolutionToken = nil
        }
    }

    private func trackPermissionShown(_ interaction: InteractionSubmission) {
        track(.permissionShown, [
            "tool_name": Self.analyticsToolName(interaction.request.toolName, source: interaction.request.source),
            "assistant": interaction.request.assistantDisplayName,
            "source_id": interaction.sourceId,
            "interaction_id": interaction.request.id.uuidString,
        ])
    }

    private func trackResolution(resolution: InteractionResolution, outcome: ResolutionOutcome) {
        guard let sent = Self.resolutionEvent(
            resolution: resolution,
            outcome: outcome,
            ending: InteractionEnding.current(for: resolution.requestId),
            origin: ControlResponseOrigin.current,
            now: now()
        ) else { return }
        track(sent.0, sent.1)
    }

    /// Pure: the event a resolution sends, or nil. An answer sends approved
    /// or denied with its origin and response, an expiry sends timeout with
    /// its reason, and an outcome without an answer sends dismissed.
    static func resolutionEvent(
        resolution: InteractionResolution,
        outcome: ResolutionOutcome,
        ending: InteractionEnding?,
        origin: ControlResponseOrigin?,
        now: Date
    ) -> (AnalyticsEvent, [String: Any])? {
        var properties: [String: Any] = [
            "tool_name": analyticsToolName(resolution.toolName, source: resolution.source),
            "assistant": resolution.assistantDisplayName,
            "latency_ms": Int(now.timeIntervalSince(resolution.receivedAt) * 1000),
            "interaction_id": resolution.requestId.uuidString,
        ]

        switch outcome {
        case .allowed, .denied:
            if let origin {
                properties["surface"] = origin.surface.rawValue
                properties["input"] = origin.input.rawValue
                properties["bulk"] = origin.bulk
            }
            if case let .answered(kind, request) = ending {
                properties.merge(responseProperties(kind: kind, request: request)) { _, response in response }
            }
            return (outcome == .allowed ? .permissionApproved : .permissionDenied, properties)
        case .expired:
            if case .agentClosed = ending {
                properties["reason"] = "agent_closed"
            } else {
                properties["reason"] = "expired"
            }
            return (.permissionTimeout, properties)
        case .unknown:
            switch ending {
            case .dismissed:
                properties["reason"] = "dismissed"
            case .answered:
                properties["reason"] = "native_prompt"
            case .removed, .agentClosed:
                properties["reason"] = "removed"
                return (.permissionDismissed, properties)
            case nil:
                return nil
            }
            if let origin {
                properties["surface"] = origin.surface.rawValue
                properties["input"] = origin.input.rawValue
            }
            return (.permissionDismissed, properties)
        case .pending:
            return nil
        }
    }

    /// Pure: what the person answered, as closed keys and counts. Never the
    /// rule text, the feedback or an answer.
    static func responseProperties(
        kind: InteractionResolutionKind,
        request: InteractionRequest
    ) -> [String: Any] {
        let isPlan = request.toolName == "ExitPlanMode"
        let questions = request.parsedQuestions ?? []
        switch kind {
        case let .decision(decision, _):
            if decision == .deny {
                return ["response": questions.isEmpty ? "deny" : "skipped"]
            }
            return ["response": isPlan ? "plan_manual" : "allow_once"]
        case let .permissions(suggestions):
            if isPlan {
                return ["response": "plan_auto_accept"]
            }
            var properties: [String: Any] = ["response": "always_allow"]
            if let suggestion = suggestions.first {
                properties["rule_type"] = ruleTypeKey(suggestion.type)
                if let destination = suggestion.destination {
                    properties["destination"] = destinationKey(destination)
                }
            }
            return properties
        case .feedback:
            return ["response": "plan_feedback"]
        case let .answers(answers):
            return [
                "response": "answered",
                "question_count": answers.count,
                "other_count": otherAnswerCount(answers, questions: questions),
            ]
        }
    }

    /// Answers typed in Other instead of picked from the question's options.
    static func otherAnswerCount(_ answers: [String: String], questions: [ParsedQuestion]) -> Int {
        answers.reduce(0) { count, answer in
            guard let question = questions.first(where: { $0.question == answer.key }) else {
                return count
            }
            let labels = Set(question.options.map(\.label))
            if labels.contains(answer.value) { return count }
            if question.multiSelect,
               !answer.value.isEmpty,
               answer.value.components(separatedBy: ", ").allSatisfy(labels.contains) {
                return count
            }
            return count + 1
        }
    }

    /// MCP tool names carry server ids and organisation names, so every MCP
    /// tool is sent as `mcp`. Grok Build names a permission request by ACP's
    /// display title, free text that often holds a command or a path, so
    /// only its closed names (ACP's tool kinds and Masko's own) are sent and
    /// any title is sent as `tool`.
    nonisolated static func analyticsToolName(_ toolName: String?, source: String? = nil) -> String {
        guard let toolName, !toolName.isEmpty else { return "unknown" }
        if toolName.lowercased().hasPrefix("mcp__") { return "mcp" }
        if AgentSource(rawSource: source) == .grokBuild, !grokBuildClosedToolNames.contains(toolName) {
            return "tool"
        }
        return toolName
    }

    /// ACP's tool call kinds, and the names Masko gives Grok Build's
    /// questions and plans.
    private nonisolated static let grokBuildClosedToolNames: Set<String> = [
        "read", "edit", "delete", "move", "search", "execute", "think", "fetch", "switch_mode", "other",
        "AskUserQuestion", "ExitPlanMode",
    ]

    /// Claude Code's permission update types, as closed keys.
    private static func ruleTypeKey(_ type: String) -> String {
        switch type {
        case "addRules": "add_rules"
        case "replaceRules": "replace_rules"
        case "removeRules": "remove_rules"
        case "setMode": "set_mode"
        case "addDirectories": "add_directories"
        case "removeDirectories": "remove_directories"
        default: "other"
        }
    }

    /// Where Claude Code saves an always-allow rule, as closed keys.
    private static func destinationKey(_ destination: String) -> String {
        switch destination {
        case "session": "session"
        case "localSettings": "local_settings"
        case "projectSettings": "project_settings"
        case "userSettings": "user_settings"
        case "cliArg": "cli_arg"
        default: "other"
        }
    }
}
