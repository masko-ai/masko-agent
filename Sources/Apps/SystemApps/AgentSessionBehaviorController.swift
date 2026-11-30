import Foundation

/// App-side policy that turns this Agent App's authoritative session facts
/// into App-owned mascot requests.
///
/// The shared session store reports facts only. This controller is retained
/// by each Agent App and uses that App's scoped `MascotContext`, so every
/// request entering the arbiter has a real App source and App id.
@MainActor
final class AgentSessionBehaviorController {
    static let workingPriority: Double = 60
    static let waitingPriority: Double = 64
    /// Just under working: "working" keeps winning the ranking
    /// and "reading" or "thinking" reach the canvas with it
    /// because they come from the same app.
    static let detailPriority: Double = 59

    private static let activityKey = "activity"
    private static let detailKey = "activity.detail"

    private var mascot: MascotContext?
    private var sessions: AgentSessionsContext?
    private var subscription: AgentSessionActivitySubscription?
    private var knownSessionIds: Set<String> = []
    private var lastActivity: [AgentSessionActivity]?

    func start(context: AppRuntimeContext) {
        stop()

        mascot = context.mascot
        sessions = context.agent.sessions
        subscription = context.agent.sessions.observeActivity { [weak self] activity in
            self?.synchronize(activity)
        }
        synchronize(context.agent.sessions.currentActivity())
    }

    func stop() {
        if let subscription, let sessions {
            sessions.stopObservingActivity(subscription)
        }
        if let mascot, !knownSessionIds.isEmpty {
            mascot.transaction { transaction in
                for sessionId in knownSessionIds {
                    transaction.clearBehavior(
                        key: Self.activityKey,
                        scope: .session(sessionId)
                    )
                    transaction.clearBehavior(
                        key: Self.detailKey,
                        scope: .session(sessionId)
                    )
                }
            }
        }
        subscription = nil
        sessions = nil
        mascot = nil
        knownSessionIds.removeAll()
        lastActivity = nil
    }

    /// A new mascot dropped every action request and may play other tools,
    /// so the detail actions are derived again from the same activity; the
    /// held behaviors stay (invariant I15).
    func mascotDidChange() {
        guard let mascot, let lastActivity else { return }
        mascot.transaction { transaction in
            for activity in lastActivity {
                let scope = MascotBehaviorScope.session(activity.sessionId)
                transaction.clearBehavior(key: Self.detailKey, scope: scope)
                if activity.phase == .running,
                   let action = activity.detail.resolvedActionName(supports: mascot.supportsInput) {
                    transaction.action(
                        action,
                        priority: Self.detailPriority,
                        mode: .background,
                        key: Self.detailKey,
                        scope: scope
                    )
                }
            }
        }
    }

    private func synchronize(_ activity: [AgentSessionActivity]) {
        let activity = activity.sorted { $0.sessionId < $1.sessionId }
        guard activity != lastActivity, let mascot else { return }
        let previous = Self.bySession(lastActivity ?? [])
        let current = Self.bySession(activity)
        lastActivity = activity

        let currentSessionIds = Set(current.keys)
        let sessionIds = knownSessionIds.union(currentSessionIds).sorted()

        // Only what changed is replaced, so a tool starting or ending does
        // not resubmit every session's "working".
        mascot.transaction { transaction in
            for sessionId in sessionIds {
                let before = previous[sessionId]
                let after = current[sessionId]
                let scope = MascotBehaviorScope.session(sessionId)

                if before?.phase != after?.phase {
                    transaction.clearBehavior(key: Self.activityKey, scope: scope)
                    switch after?.phase {
                    case .idle?, nil:
                        break
                    case .running?:
                        transaction.behavior(
                            .working,
                            priority: Self.workingPriority,
                            mode: .background,
                            key: Self.activityKey,
                            scope: scope
                        )
                    case .compacting?:
                        transaction.behavior(
                            .waiting,
                            priority: Self.waitingPriority,
                            mode: .background,
                            key: Self.activityKey,
                            scope: scope
                        )
                    }
                }

                guard before?.phase != after?.phase || before?.detail != after?.detail else { continue }
                transaction.clearBehavior(key: Self.detailKey, scope: scope)
                if after?.phase == .running,
                   let action = after?.detail.resolvedActionName(supports: mascot.supportsInput) {
                    transaction.action(
                        action,
                        priority: Self.detailPriority,
                        mode: .background,
                        key: Self.detailKey,
                        scope: scope
                    )
                }
            }
        }

        knownSessionIds = currentSessionIds
    }

    private static func bySession(
        _ activity: [AgentSessionActivity]
    ) -> [String: AgentSessionActivity] {
        Dictionary(activity.map { ($0.sessionId, $0) }, uniquingKeysWith: { first, _ in first })
    }
}
