import Testing
import Foundation
@testable import masko

// MARK: - CodexSystemAppTests

/// Tests for the Codex ``AgentSystemApp``, the app-layer wrapper around ``CodexSource``.
///
/// Covers manifest identity, availability delegation, event routing through
/// the onEvent closure callback (JSONL monitor path), app lifecycle
/// (start / stop), and delegation of agent lifecycle outputs through
/// `context.agent.lifecycle`.
@Suite("Codex AgentSystemApp")
@MainActor
struct CodexSystemAppTests {

    // MARK: - Helpers

    private struct ToastCall: Equatable {
        let title: String
        let body: String?
        let category: NotificationCategory
        let sessionId: String?
        let duration: TimeInterval
    }

    private func makeContext(
        onSessionRecord: @escaping (AgentSessionEvent) -> Void = { _ in },
        onTokenRecord: @escaping (AgentEvent) -> Void = { _ in },
        onShowToast: @escaping (String, String?, NotificationCategory, String?, TimeInterval) -> Void = { _, _, _, _, _ in },
        onMascotBehavior: @escaping (MascotBehaviorFamily, Double, MascotInputMode) -> String = { _, _, _ in "" },
        onMascotBehaviorDedupeKey: @escaping (String?) -> Void = { _ in },
        onMascotClear: @escaping (String) -> Void = { _ in },
        onMascotClearBehavior: @escaping (String, MascotBehaviorScope) -> Void = { _, _ in },
        permissions: AgentPermissionsContext? = nil
    ) -> AppRuntimeContext {
        let agent = AgentContext(
            sessions: AgentSessionsContext(record: onSessionRecord),
            tokens: AgentTokensContext(record: onTokenRecord),
            permissions: permissions ?? .noop,
            lifecycle: AgentLifecycleContext { input in
                guard let toast = AgentLifecycleResolver.resolve(input).notificationToast else { return }
                onShowToast(
                    toast.title,
                    toast.body,
                    toast.category,
                    toast.sessionId,
                    toast.duration
                )
            }
        )
        return AppRuntimeContext(
            mascot: MascotContext(
                behavior: { family, priority, mode, _, _, _, _, dedupeKey in
                    onMascotBehaviorDedupeKey(dedupeKey)
                    return onMascotBehavior(family, priority, mode)
                },
                clear: onMascotClear,
                clearBehaviorByKey: onMascotClearBehavior
            ),
            interactions: .noop,
            haptics: .noop,
            agent: agent
        )
    }

    // MARK: - Identity

    @Test("app id is 'codex'")
    func appId() {
        #expect(AgentSystemApp(spec: .codex).id == "codex")
    }

    // MARK: - Availability

    @Test("isAvailable delegates to CodexSource (does not crash)")
    func isAvailableDoesNotCrash() {
        let app = AgentSystemApp(spec: .codex)
        // The exact return value depends on whether Codex is installed.
        // We only assert the call completes without crashing.
        _ = app.isAvailable()
    }

    // MARK: - Start / event flow

    @Test("codex_token_count notification triggers context.tokens.record")
    func codexTokenCountTriggersTokenRecord() {
        var recorded: [AgentEvent] = []
        let context = makeContext(
            onTokenRecord: { recorded.append($0) }
        )
        let app = AgentSystemApp(spec: .codex)

        let event = AgentEvent(
            hookEventName: "Notification",
            sessionId: "tok-session",
            notificationType: "codex_token_count",
            inputTokens: 300,
            outputTokens: 100
        )
        app.handle(event: event, context: context)

        #expect(recorded.count == 1, "codex_token_count must call context.tokens.record once")
        #expect(recorded.first?.notificationType == "codex_token_count")
    }

    @Test("Stop event triggers context.tokens.record")
    func stopEventTriggersTokenRecord() {
        var recorded: [AgentEvent] = []
        let context = makeContext(
            onTokenRecord: { recorded.append($0) }
        )
        let app = AgentSystemApp(spec: .codex)

        let event = AgentEvent(
            hookEventName: "Stop",
            sessionId: "stop-session",
            inputTokens: 50,
            outputTokens: 25
        )
        app.handle(event: event, context: context)

        #expect(recorded.count == 1, "Stop must call context.tokens.record once")
        #expect(recorded.first?.hookEventName == "Stop")
    }

    @Test("clean Stop event shows task-completed toast")
    func cleanStopShowsTaskCompletedToast() {
        var toasts: [ToastCall] = []
        let context = makeContext(
            onShowToast: { title, body, category, sessionId, duration in
                toasts.append(ToastCall(
                    title: title,
                    body: body,
                    category: category,
                    sessionId: sessionId,
                    duration: duration
                ))
            },
            permissions: AgentPermissionsContext(
                cache: { _, _, _, _, _ in },
                dismissByToolUseId: { _, _ in },
                dismissForAgent: { _, _ in },
                hasActivePermissionRequest: { _ in false },
                dismissToastsForSession: { _ in }
            )
        )
        let app = AgentSystemApp(spec: .codex)

        app.handle(
            event: AgentEvent(
                hookEventName: "Stop",
                sessionId: "codex-stop",
                cwd: "/Users/test/MyCodexProject",
                source: "codex-cli",
                reason: "completed"
            ),
            context: context
        )

        #expect(toasts.count == 1)
        #expect(toasts.first?.title == "MyCodexProject")
        #expect(toasts.first?.body == "Task completed")
        #expect(toasts.first?.category == .taskCompleted)
        #expect(toasts.first?.sessionId == "codex-stop")
        #expect(toasts.first?.duration == 8)
    }

    @Test("interrupted Stop event does not show task-completed toast")
    func interruptedStopDoesNotShowTaskCompletedToast() {
        var toasts: [ToastCall] = []
        let context = makeContext(
            onShowToast: { title, body, category, sessionId, duration in
                toasts.append(ToastCall(
                    title: title,
                    body: body,
                    category: category,
                    sessionId: sessionId,
                    duration: duration
                ))
            },
            permissions: AgentPermissionsContext(
                cache: { _, _, _, _, _ in },
                dismissByToolUseId: { _, _ in },
                dismissForAgent: { _, _ in },
                hasActivePermissionRequest: { _ in false },
                dismissToastsForSession: { _ in }
            )
        )
        let app = AgentSystemApp(spec: .codex)

        app.handle(
            event: AgentEvent(
                hookEventName: "Stop",
                sessionId: "codex-stop",
                source: "codex-cli",
                reason: "interrupted"
            ),
            context: context
        )

        #expect(toasts.isEmpty)
    }

    @Test("Stop with pending permission does not show task-completed toast")
    func pendingStopDoesNotShowTaskCompletedToast() {
        var toasts: [ToastCall] = []
        let context = makeContext(
            onShowToast: { title, body, category, sessionId, duration in
                toasts.append(ToastCall(
                    title: title,
                    body: body,
                    category: category,
                    sessionId: sessionId,
                    duration: duration
                ))
            },
            permissions: AgentPermissionsContext(
                cache: { _, _, _, _, _ in },
                dismissByToolUseId: { _, _ in },
                dismissForAgent: { _, _ in },
                hasActivePermissionRequest: { _ in true },
                dismissToastsForSession: { _ in }
            )
        )
        let app = AgentSystemApp(spec: .codex)

        app.handle(
            event: AgentEvent(
                hookEventName: "Stop",
                sessionId: "codex-stop",
                source: "codex-cli",
                reason: "completed"
            ),
            context: context
        )

        #expect(toasts.isEmpty)
    }

    @Test("SessionStart event does not trigger context.tokens.record")
    func sessionStartDoesNotRecord() {
        var recorded: [AgentEvent] = []
        let context = makeContext(
            onTokenRecord: { recorded.append($0) }
        )
        let app = AgentSystemApp(spec: .codex)

        app.handle(
            event: AgentEvent(hookEventName: "SessionStart", sessionId: "s1"),
            context: context
        )

        #expect(recorded.isEmpty, "SessionStart must not call context.tokens.record")
    }

    @Test("session lifecycle mapping records Codex-specific compact continuation")
    func sessionLifecycleMappingRecordsCodexSpecificKinds() {
        var recorded: [AgentSessionEvent] = []
        let context = makeContext(onSessionRecord: { recorded.append($0) })
        let app = AgentSystemApp(spec: .codex)

        app.handle(event: AgentEvent(hookEventName: "SessionStart", sessionId: "codex-session"), context: context)
        app.handle(event: AgentEvent(hookEventName: "PreToolUse", sessionId: "codex-session"), context: context)
        app.handle(event: AgentEvent(hookEventName: "PreCompact", sessionId: "codex-session"), context: context)
        app.handle(event: AgentEvent(hookEventName: "PostCompact", sessionId: "codex-session"), context: context)
        app.handle(event: AgentEvent(hookEventName: "SessionEnd", sessionId: "codex-session"), context: context)

        #expect(recorded.map(\.kind) == [
            .started,
            .running,
            .compacting,
            .running,
            .ended
        ])
    }

    @Test("cleanup stale runs only on Codex session boundaries")
    func cleanupStaleRunsOnlyOnSessionBoundaries() {
        var cleanupCount = 0
        let permissions = AgentPermissionsContext(
            cache: { _, _, _, _, _ in },
            dismissByToolUseId: { _, _ in },
            dismissForAgent: { _, _ in },
            hasActivePermissionRequest: { _ in false },
            dismissToastsForSession: { _ in },
            cleanupStale: { cleanupCount += 1 }
        )
        let context = makeContext(permissions: permissions)
        let app = AgentSystemApp(spec: .codex)

        for hookEventName in [
            "UserPromptSubmit",
            "PreToolUse",
            "PostToolUse",
            "PermissionRequest",
            "PreCompact",
            "PostCompact",
            "Stop"
        ] {
            app.handle(event: AgentEvent(hookEventName: hookEventName, sessionId: "codex-session"), context: context)
        }
        #expect(cleanupCount == 0)

        app.handle(event: AgentEvent(hookEventName: "SessionStart", sessionId: "codex-session"), context: context)
        app.handle(event: AgentEvent(hookEventName: "SessionEnd", sessionId: "codex-session"), context: context)

        #expect(cleanupCount == 2)
    }

    @Test("PreToolUse caches tool-use id for later cleanup")
    func preToolUseCachesPermissionCorrelation() {
        var cached: [(String, String?, String, String)] = []
        var dismissed: [(String, String)] = []
        let context = makeContext(
            permissions: AgentPermissionsContext(
                cache: { sessionId, agentId, toolName, toolUseId, _ in
                    cached.append((sessionId, agentId, toolName, toolUseId))
                },
                dismissByToolUseId: { sessionId, toolUseId in
                    dismissed.append((sessionId, toolUseId))
                },
                dismissForAgent: { _, _ in },
                hasActivePermissionRequest: { _ in true },
                dismissToastsForSession: { _ in }
            )
        )
        let app = AgentSystemApp(spec: .codex)

        app.handle(
            event: AgentEvent(
                hookEventName: "PreToolUse",
                sessionId: "codex-session",
                toolName: "Bash",
                toolUseId: "call-1"
            ),
            context: context
        )

        #expect(cached.count == 1)
        #expect(cached.first?.0 == "codex-session")
        #expect(cached.first?.2 == "Bash")
        #expect(cached.first?.3 == "call-1")
        #expect(dismissed.count == 1)
        #expect(dismissed.first?.0 == "codex-session")
        #expect(dismissed.first?.1 == "call-1")
    }

    @Test("PreToolUse records a running phase and pushes no imperative working behavior")
    func preToolUseRecordsRunningPhase() {
        var records: [AgentSessionEvent] = []
        var behaviors: [(MascotBehaviorFamily, Double, MascotInputMode)] = []
        let context = makeContext(
            onSessionRecord: { records.append($0) },
            onMascotBehavior: { family, priority, mode in
                behaviors.append((family, priority, mode))
                return "behavior-\(behaviors.count - 1)"
            }
        )
        let app = AgentSystemApp(spec: .codex)

        app.handle(
            event: AgentEvent(
                hookEventName: "PreToolUse",
                sessionId: "codex-session",
                toolName: "Bash",
                toolUseId: "call-1"
            ),
            context: context
        )

        // Working is derived from session phase by the Codex App, so
        // the app records the running phase but pushes no imperative behavior.
        #expect(records.map(\.kind) == [.running])
        #expect(behaviors.isEmpty)
    }

    @Test("Compact events record phases and push no imperative activity behavior")
    func compactEventsRecordPhasesWithoutActivityBehavior() {
        var records: [AgentSessionEvent] = []
        var behaviors: [(MascotBehaviorFamily, Double, MascotInputMode)] = []
        var dedupeKeys: [String?] = []
        var clears: [String] = []
        var clearKeys: [(String, MascotBehaviorScope)] = []
        let context = makeContext(
            onSessionRecord: { records.append($0) },
            onMascotBehavior: { family, priority, mode in
                let id = "behavior-\(behaviors.count)"
                behaviors.append((family, priority, mode))
                return id
            },
            onMascotBehaviorDedupeKey: { dedupeKeys.append($0) },
            onMascotClear: { clears.append($0) },
            onMascotClearBehavior: { clearKeys.append(($0, $1)) }
        )
        let app = AgentSystemApp(spec: .codex)

        app.handle(event: AgentEvent(hookEventName: "PreCompact", sessionId: "codex-session"), context: context)
        app.handle(event: AgentEvent(hookEventName: "PostCompact", sessionId: "codex-session"), context: context)

        // The handler records phase facts. The Codex AgentSystemApp's retained session
        // controller observes them and owns the scoped activity request, so the
        // handler emits no direct behavior requests or clears.
        #expect(records.map(\.kind) == [.compacting, .running])
        #expect(behaviors.isEmpty)
        #expect(!dedupeKeys.contains("session:codex-session:activity"))
        #expect(clears.isEmpty)
        #expect(!clearKeys.contains { $0.0 == "activity" })
    }

    @Test("PostToolUse dismisses matching Codex permission preview")
    func postToolUseDismissesMatchingPreview() {
        var dismissed: [(String, String)] = []
        let context = makeContext(
            permissions: AgentPermissionsContext(
                cache: { _, _, _, _, _ in },
                dismissByToolUseId: { sessionId, toolUseId in
                    dismissed.append((sessionId, toolUseId))
                },
                dismissForAgent: { _, _ in },
                hasActivePermissionRequest: { _ in false },
                dismissToastsForSession: { _ in }
            )
        )
        let app = AgentSystemApp(spec: .codex)

        app.handle(
            event: AgentEvent(
                hookEventName: "PostToolUse",
                sessionId: "codex-session",
                toolUseId: "call-1"
            ),
            context: context
        )

        #expect(dismissed.count == 1)
        #expect(dismissed.first?.0 == "codex-session")
        #expect(dismissed.first?.1 == "call-1")
    }

    // MARK: - Stop / teardown

    @Test("stop() before start() does not crash")
    func stopBeforeStartIsIdempotent() {
        let app = AgentSystemApp(spec: .codex)
        app.stop()
    }

    @Test("stop() called twice does not crash")
    func stopTwiceIsIdempotent() throws {
        let app = AgentSystemApp(spec: .codex)
        try app.start(context: makeContext())
        app.stop()
        app.stop()
    }
}
