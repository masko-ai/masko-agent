import Foundation

/// What makes one coding agent integration different from another. Every
/// agent runs the same ``AgentSystemApp`` algorithm; only this data changes.
@MainActor
struct AgentAppSpec {
    /// Rules for the permission cards an agent can raise. Agents without
    /// permission cards (Cursor) leave ``AgentAppSpec/permissions`` nil.
    struct PermissionRules {
        /// The event that carries the tool-use id to cache before the
        /// matching permission card arrives.
        let cacheOn: HookEventType
        /// A tool call that starts while a card is open means the agent moved
        /// past it, so the matching card is dismissed right away.
        let dismissOnCacheWhileActive: Bool
        /// Events after which every card of the agent is stale.
        let dismissAllOn: Set<HookEventType>
        /// Events that resolve one card, matched by tool-use id.
        let dismissByToolUseOn: Set<HookEventType>
        /// Events of `dismissAllOn` that leave question cards open: the
        /// agent asks without blocking the turn, so the turn can end while
        /// the question waits for its answer.
        var keepsQuestionsOn: Set<HookEventType> = []
    }

    /// Lifecycle mapping for session facts. Its source's `appId` is the app id, so
    /// the existing app ids and connector routing stay the same.
    let policy: AgentLifecycleMappingPolicy
    let connectorId: String
    let isAvailable: @MainActor () -> Bool
    /// Mascot attention priority while an interaction waits for the user.
    let attentionPriority: Double
    /// Hermes can send blank session ids; it trims them and skips permission
    /// work for events without one.
    let trimsSessionId: Bool
    let permissions: PermissionRules?
    let recordsTokens: (AgentEvent) -> Bool
    let skipsLifecycleToast: (AgentEvent) -> Bool
    let responseHandler: @MainActor (ResponseTransport) -> InteractionResponseHandling

    var id: String { policy.sessionSource.appId }
}

/// The native system app for every coding agent integration. It records the
/// agent's session facts, keeps permission cards in step with the session,
/// records tokens, shows the lifecycle toast, and holds attention while an
/// interaction waits. ``AgentSessionBehaviorController`` turns the recorded
/// facts into mascot requests.
@MainActor
final class AgentSystemApp: MaskoAgentSystemApp {
    let spec: AgentAppSpec
    let subscriptions: [MaskoAppSubscription]
    private let sessionBehavior = AgentSessionBehaviorController()

    var id: String { spec.id }

    init(spec: AgentAppSpec) {
        self.spec = spec
        self.subscriptions = [.connector(spec.connectorId), .interaction(spec.connectorId)]
    }

    func isAvailable() -> Bool { spec.isAvailable() }

    func start(context: AppRuntimeContext) throws {
        sessionBehavior.start(context: context)
    }

    func stop() {
        sessionBehavior.stop()
    }

    func onMascotChanged(_ mascot: MascotRuntimeSnapshot) {
        sessionBehavior.mascotDidChange()
    }

    func onConnectorEvent(_ event: AgentEvent, from connectorId: String, context: AppRuntimeContext) {
        handle(event: event, context: context)
    }

    func onConnectorInteraction(
        _ interaction: ConnectorInteraction,
        from connectorId: String,
        context: AppRuntimeContext
    ) async {
        let requestId = context.mascot.behavior(
            .attention,
            priority: spec.attentionPriority,
            mode: .interrupt,
            dedupeKey: nil
        )
        defer {
            if let requestId { context.mascot.clear(requestId) }
        }
        await context.interactions.request(interaction.withResponseHandler(
            spec.responseHandler(interaction.transport)
        ))
    }

    func handle(event: AgentEvent, context: AppRuntimeContext) {
        guard let eventType = event.eventType else { return }

        if let sessionEvent = AgentEventLifecycleMapper.sessionEvent(from: event, policy: spec.policy) {
            context.agent.sessions.record(sessionEvent)
        }
        // sessionBehavior observes the recorded fact and owns the mascot request.

        if let rules = spec.permissions {
            handlePermissions(event, eventType: eventType, rules: rules, context: context)
        }

        if spec.recordsTokens(event) {
            context.agent.tokens.record(event)
        }

        guard !spec.skipsLifecycleToast(event) else { return }
        context.showAgentLifecycleToastIfNeeded(for: event, sourceId: spec.id)
    }

    private func handlePermissions(
        _ event: AgentEvent,
        eventType: HookEventType,
        rules: AgentAppSpec.PermissionRules,
        context: AppRuntimeContext
    ) {
        let permissions = context.agent.permissions
        if eventType == .sessionStart || eventType == .sessionEnd {
            permissions.cleanupStale()
        }

        let sessionId: String?
        if spec.trimsSessionId {
            let trimmed = event.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines)
            sessionId = trimmed?.isEmpty == false ? trimmed : nil
        } else {
            sessionId = event.sessionId ?? ""
        }
        guard let sessionId else { return }

        // Cache the tool-use id before the matching card arrives so it can be
        // correlated and dismissed precisely later.
        if eventType == rules.cacheOn,
           let toolUseId = event.toolUseId,
           let toolName = event.toolName {
            permissions.cache(
                sessionId, event.agentId, toolName, toolUseId, event.toolInput?["command"]?.value as? String
            )
            // Only an open card of this call closes. A miss must not leave a
            // tombstone: the call's own card may still be on its way, and a
            // tool start is not its answer (invariant I05).
            if rules.dismissOnCacheWhileActive, permissions.hasActivePermissionRequest(sessionId) {
                (permissions.dismissOpenByToolUseId ?? permissions.dismissByToolUseId)(sessionId, toolUseId)
            }
        }

        // Auto-dismiss cards when the session moves on.
        if rules.dismissAllOn.contains(eventType) {
            if rules.keepsQuestionsOn.contains(eventType) {
                (permissions.dismissForAgentKeepingQuestions ?? permissions.dismissForAgent)(sessionId, event.agentId)
            } else {
                permissions.dismissForAgent(sessionId, event.agentId)
            }
        } else if rules.dismissByToolUseOn.contains(eventType), let toolUseId = event.toolUseId {
            permissions.dismissByToolUseId(sessionId, toolUseId)
        }

        // Dismiss session toasts when the user resumes typing.
        if eventType == .userPromptSubmit {
            permissions.dismissToastsForSession(sessionId)
        }
    }
}

// MARK: - Specs

extension AgentAppSpec {
    private static let toolResultEvents: Set<HookEventType> = [.postToolUse, .postToolUseFailure]
    private static let permissionResultEvents: Set<HookEventType> = [
        .permissionResult, .permissionDenied, .postToolUse, .postToolUseFailure
    ]
    private static let stopEvents: Set<HookEventType> = [
        .stop, .stopFailure, .stopCancelled, .interrupt, .sessionEnd, .userPromptSubmit
    ]

    /// Claude Code over its hooks. The shared ``LocalServer`` delivers its
    /// hook payloads; ``ClaudeCodeSource`` answers permission cards.
    static let claudeCode = AgentAppSpec(
        policy: .claudeCode,
        connectorId: "claude-code-hooks",
        isAvailable: { true },
        attentionPriority: 95,
        trimsSessionId: false,
        permissions: PermissionRules(
            cacheOn: .preToolUse,
            dismissOnCacheWhileActive: false,
            dismissAllOn: [.stop, .userPromptSubmit, .sessionEnd],
            dismissByToolUseOn: toolResultEvents
        ),
        recordsTokens: { $0.eventType == .stop || $0.eventType == .stopFailure },
        skipsLifecycleToast: { _ in false },
        responseHandler: { TransportInteractionResponseHandler(transport: $0) }
    )

    /// Codex over hooks, with ``CodexSessionMonitor`` tailing the session logs
    /// as a fallback.
    static let codex = AgentAppSpec(
        policy: .codex,
        connectorId: "codex-hooks",
        isAvailable: { CodexSource.isAvailable() },
        attentionPriority: 95,
        trimsSessionId: false,
        permissions: PermissionRules(
            cacheOn: .preToolUse,
            dismissOnCacheWhileActive: true,
            // A session that ended leaves no card behind (invariant I08).
            dismissAllOn: [.stop, .userPromptSubmit, .sessionEnd],
            dismissByToolUseOn: toolResultEvents,
            // Codex Desktop asks async questions (`request_user_input_async`)
            // whose card stays past the turn's Stop until the answer, which
            // Codex reports as UserPromptSubmit.
            keepsQuestionsOn: [.stop]
        ),
        recordsTokens: { $0.notificationType == "codex_token_count" || $0.eventType == .stop },
        // A turn that ends on a question is waiting for the user, not done:
        // CodexSource shows the question card instead.
        skipsLifecycleToast: { $0.eventType == .stop && $0.isLikelyCodexQuestionPrompt },
        responseHandler: { NativePromptInteractionResponseHandler(transport: $0) }
    )

    /// Cursor over its hooks. Cursor raises no permission cards here.
    static let cursor = AgentAppSpec(
        policy: .cursor,
        connectorId: "cursor-hooks",
        isAvailable: {
            ToolVersionProbe.detectCursorDesktop() != "not-installed"
                || ToolVersionProbe.detectCursorCLI() != "not-detected"
        },
        attentionPriority: 90,
        trimsSessionId: false,
        permissions: nil,
        recordsTokens: { _ in false },
        skipsLifecycleToast: { _ in false },
        responseHandler: { NativePromptInteractionResponseHandler(transport: $0) }
    )

    /// Hermes Agent over its local plugin. Masko answers `clarify` questions;
    /// dangerous command approvals stay on Hermes' own security surface.
    static let hermes = AgentAppSpec(
        policy: .hermes,
        connectorId: "hermes",
        isAvailable: { HermesPluginInstaller.isHermesAvailable() },
        attentionPriority: 95,
        trimsSessionId: true,
        permissions: PermissionRules(
            cacheOn: .preToolUse,
            dismissOnCacheWhileActive: true,
            dismissAllOn: [.stop, .stopFailure, .userPromptSubmit, .sessionEnd],
            dismissByToolUseOn: toolResultEvents
        ),
        recordsTokens: { $0.notificationType == "hermes_token_count" || $0.eventType == .stop },
        skipsLifecycleToast: { _ in false },
        responseHandler: { TransportInteractionResponseHandler(transport: $0) }
    )

    /// Kimi Code over its hooks; questions open its terminal.
    static let kimiCode = AgentAppSpec(
        policy: .kimiCode,
        connectorId: "kimi-code-hooks",
        isAvailable: { KimiCodeSource().isAvailable() },
        attentionPriority: 95,
        trimsSessionId: false,
        permissions: PermissionRules(
            cacheOn: .preToolUse,
            dismissOnCacheWhileActive: false,
            dismissAllOn: [.stop, .stopFailure, .interrupt, .sessionEnd, .userPromptSubmit],
            dismissByToolUseOn: [.permissionResult, .postToolUse, .postToolUseFailure]
        ),
        recordsTokens: { _ in false },
        skipsLifecycleToast: { _ in false },
        responseHandler: { NativePromptInteractionResponseHandler(transport: $0) }
    )

    /// OpenCode over its plugin, which answers questions and permissions
    /// directly.
    static let openCode = AgentAppSpec(
        policy: .openCode,
        connectorId: "opencode-plugin",
        isAvailable: { OpenCodePluginInstaller.isOpenCodeAvailable() },
        attentionPriority: 95,
        trimsSessionId: false,
        permissions: PermissionRules(
            cacheOn: .permissionRequest,
            dismissOnCacheWhileActive: false,
            dismissAllOn: stopEvents,
            dismissByToolUseOn: permissionResultEvents
        ),
        recordsTokens: { _ in false },
        skipsLifecycleToast: { _ in false },
        responseHandler: { TransportInteractionResponseHandler(transport: $0) }
    )

    /// Grok Build over hooks and ACP. ACP transports answer in place; the
    /// others fall back to Grok's own prompt.
    static let grokBuild = AgentAppSpec(
        policy: .grokBuild,
        connectorId: "grok-build-hooks",
        isAvailable: { GrokBuildSource().isAvailable() },
        attentionPriority: 95,
        trimsSessionId: false,
        permissions: PermissionRules(
            cacheOn: .preToolUse,
            dismissOnCacheWhileActive: false,
            dismissAllOn: stopEvents,
            dismissByToolUseOn: permissionResultEvents
        ),
        recordsTokens: { _ in false },
        skipsLifecycleToast: { _ in false },
        responseHandler: { transport in
            if transport.capabilities.contains(.permissionResponse)
                || transport.capabilities.contains(.updatedInput) {
                return TransportInteractionResponseHandler(transport: transport)
            }
            return NativePromptInteractionResponseHandler(transport: transport)
        }
    )

    /// Every agent integration, in registration order.
    static let all: [AgentAppSpec] = [claudeCode, codex, kimiCode, grokBuild, openCode, cursor, hermes]
}
