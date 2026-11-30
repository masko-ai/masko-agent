import Foundation

/// Builds agent-only runtime capabilities for system apps such as Claude Code
/// and Codex.
///
/// `AppRuntimeManager` owns app lifecycle. This type owns the agent capability
/// namespace so the generic runtime manager does not need to know how session
/// memory, permission lifecycle, token recording, and lifecycle arbitration are
/// wired.
@MainActor
struct AppRuntimeAgentControl {
    private let recordSession: (AgentSessionEvent) -> Void
    private let currentSessionActivity: (AgentSource) -> [AgentSessionActivity]
    private let observeSessionActivity: (
        AgentSource,
        @escaping ([AgentSessionActivity]) -> Void
    ) -> AgentSessionActivitySubscription
    private let stopObservingSessionActivity: (AgentSessionActivitySubscription) -> Void
    private let tokenLedger: TokenLedger?
    private let interactionLifecycle: InteractionLifecycleChannel
    private let notificationChannel: NotificationChannel

    init(
        recordSession: @escaping (AgentSessionEvent) -> Void,
        currentSessionActivity: @escaping (AgentSource) -> [AgentSessionActivity],
        observeSessionActivity: @escaping (
            AgentSource,
            @escaping ([AgentSessionActivity]) -> Void
        ) -> AgentSessionActivitySubscription,
        stopObservingSessionActivity: @escaping (AgentSessionActivitySubscription) -> Void,
        tokenLedger: TokenLedger?,
        interactionLifecycle: InteractionLifecycleChannel,
        notificationChannel: NotificationChannel
    ) {
        self.recordSession = recordSession
        self.currentSessionActivity = currentSessionActivity
        self.observeSessionActivity = observeSessionActivity
        self.stopObservingSessionActivity = stopObservingSessionActivity
        self.tokenLedger = tokenLedger
        self.interactionLifecycle = interactionLifecycle
        self.notificationChannel = notificationChannel
    }

    func context(for source: AgentSource, mascot: MascotContext) -> AgentContext {
        AgentContext(
            sessions: AgentSessionsContext(
                record: { event in recordSession(event) },
                currentActivity: {
                    currentSessionActivity(source)
                },
                observeActivity: { observer in
                    observeSessionActivity(source, observer)
                },
                stopObservingActivity: { subscription in
                    stopObservingSessionActivity(subscription)
                }
            ),
            tokens: AgentTokensContext(
                record: { event in tokenLedger?.record(event: event) }
            ),
            permissions: AgentPermissionsContext(
                cache: { sessionId, agentId, toolName, toolUseId, command in
                    interactionLifecycle.cachePreToolUse(
                        sessionId: sessionId,
                        agentId: agentId,
                        toolName: toolName,
                        toolUseId: toolUseId,
                        command: command
                    )
                },
                dismissByToolUseId: { sessionId, toolUseId in
                    interactionLifecycle.dismissByToolUseId(sessionId: sessionId, toolUseId: toolUseId)
                },
                dismissForAgent: { sessionId, agentId in
                    interactionLifecycle.dismissForAgent(sessionId: sessionId, agentId: agentId)
                },
                hasActivePermissionRequest: { sessionId in
                    interactionLifecycle.hasActiveInteraction(sessionId: sessionId)
                },
                dismissToastsForSession: { sessionId in
                    notificationChannel.dismissToastsForSession(sessionId)
                },
                cleanupStale: {
                    interactionLifecycle.cleanupStaleInteractions()
                },
                dismissOpenByToolUseId: { sessionId, toolUseId in
                    interactionLifecycle.dismissOpenByToolUseId(sessionId: sessionId, toolUseId: toolUseId)
                },
                dismissForAgentKeepingQuestions: { sessionId, agentId in
                    interactionLifecycle.dismissForAgent(sessionId: sessionId, agentId: agentId, keepingQuestions: true)
                }
            ),
            lifecycle: Self.lifecycleContext(notificationChannel: notificationChannel, mascot: mascot)
        )
    }

    /// Resolves each lifecycle input with ``AgentLifecycleResolver`` and
    /// delivers the decision.
    static func lifecycleContext(
        notificationChannel: NotificationChannel,
        mascot: MascotContext
    ) -> AgentLifecycleContext {
        let completedTurns = CompletedTurnFilter()
        return AgentLifecycleContext { input in
            guard !completedTurns.isRepeat(input) else { return }
            deliver(AgentLifecycleResolver.resolve(input), notificationChannel: notificationChannel, mascot: mascot)
        }
    }

    /// One turn ends once. The real Stop hook and the transcript monitor's
    /// Stop (Claude Code) or two Stop events (OpenCode) can both report the
    /// same end, in either order; only the first gets the toast and the
    /// celebration. A new prompt starts a new turn, whose end always counts,
    /// however soon it comes (invariant I33).
    @MainActor
    final class CompletedTurnFilter {
        static let window: TimeInterval = 15

        private var lastCompleted: [String: Date] = [:]

        func isRepeat(_ input: AgentLifecycleInput, now: Date = Date()) -> Bool {
            let key = "\(input.source)|\(input.sessionId)"
            if input.kind == .started {
                lastCompleted.removeValue(forKey: key)
                return false
            }
            guard input.kind == .completed else { return false }
            lastCompleted = lastCompleted.filter { now.timeIntervalSince($0.value) < Self.window }
            if lastCompleted[key] != nil { return true }
            lastCompleted[key] = now
            return false
        }
    }

    static func deliver(
        _ decision: ControlDecision,
        notificationChannel: NotificationChannel,
        mascot: MascotContext
    ) {
        if let toast = decision.notificationToast {
            // The account badge rides in the payload so the task-complete
            // renderer can show which Claude account finished the task.
            let badgePayload = toast.accountBadge.flatMap { try? JSONEncoder().encode($0) }
            notificationChannel.showToast(
                title: toast.title,
                body: toast.body,
                category: toast.category,
                sourceId: toast.sourceId,
                payloadType: badgePayload != nil ? "agent.account-badge" : nil,
                payload: badgePayload,
                sessionId: toast.sessionId,
                duration: toast.duration
            )
        }
        if !decision.mascotRequestedInputs.isEmpty {
            mascot.transaction { transaction in
                for request in decision.mascotRequestedInputs {
                    transaction.submit(request)
                }
            }
        }
    }
}
