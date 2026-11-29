import XCTest
@testable import masko

/// Tests for ``AgentSystemApp/handle(event:context:)`` with the Claude Code spec.
///
/// Each test builds a spy ``AppRuntimeContext`` whose closure properties
/// record every call, then asserts that `handle()` produces the expected
/// side effects without touching any real stores.
///
/// ## What is tested here vs elsewhere
///
/// `handle()` submits app-owned notifications through
/// `context.notifications`. Agent lifecycle outputs are delegated through
/// `context.agent.lifecycle`,
/// while Claude-specific side effects stay in this app:
/// - Permission card caching/dismissal (synchronous, idempotent)
/// - Session facts consumed by the App's retained behavior controller
/// - Token recording
@MainActor
final class ClaudeCodeSystemAppTests: XCTestCase {

    // MARK: - Spy helpers

    /// Captures every call to `NotificationsContext.showToast`.
    struct ToastCall: Equatable {
        let title: String
        let body: String?
        let category: NotificationCategory
        let sessionId: String?
        let duration: TimeInterval
    }

    /// Lightweight spy that records side-effect calls.
    final class Spy {
        var toasts: [ToastCall] = []
        var dismissedToastSessions: [String] = []
        var hasActivePermissionRequestResult = false
        var cachedPreToolUses: [(sessionId: String, agentId: String?, toolName: String, toolUseId: String)] = []
        var dismissedForAgents: [(sessionId: String, agentId: String?)] = []
        var dismissedByToolUseIds: [(sessionId: String, toolUseId: String)] = []
        var cleanupStaleCount = 0
        var recordedSessionEvents: [AgentSessionEvent] = []
        var recordedTokenEvents: [AgentEvent] = []
        var mascotRequestedInputs: [MascotRequestedInput] = []
        var mascotBehaviorRequests: [
            (
                id: String,
                family: MascotBehaviorFamily,
                priority: Double,
                mode: MascotInputMode,
                ttl: TimeInterval?,
                dedupeKey: String?
            )
        ] = []
        var clearedMascotRequestIds: [String] = []
        var clearedMascotBehaviorKeys: [(key: String, scope: MascotBehaviorScope)] = []
    }

    /// Build a complete ``AppRuntimeContext`` that routes all calls through `spy`.
    private func makeContext(spy: Spy) -> AppRuntimeContext {
        let agentTokens = AgentTokensContext(
            record: { event in spy.recordedTokenEvents.append(event) }
        )
        let agentPermissions = AgentPermissionsContext(
            cache: { sessionId, agentId, toolName, toolUseId, _ in
                spy.cachedPreToolUses.append((sessionId, agentId, toolName, toolUseId))
            },
            dismissByToolUseId: { sessionId, toolUseId in
                spy.dismissedByToolUseIds.append((sessionId, toolUseId))
            },
            dismissForAgent: { sessionId, agentId in
                spy.dismissedForAgents.append((sessionId, agentId))
            },
            hasActivePermissionRequest: { _ in spy.hasActivePermissionRequestResult },
            dismissToastsForSession: { sessionId in
                spy.dismissedToastSessions.append(sessionId)
            },
            cleanupStale: {
                spy.cleanupStaleCount += 1
            }
        )
        let agent = AgentContext(
            sessions: AgentSessionsContext(record: { event in
                spy.recordedSessionEvents.append(event)
            }),
            tokens: agentTokens,
            permissions: agentPermissions,
            lifecycle: AgentLifecycleContext { input in
                let decision = AgentLifecycleResolver.resolve(input)
                if let toast = decision.notificationToast {
                    spy.toasts.append(ToastCall(
                        title: toast.title, body: toast.body, category: toast.category,
                        sessionId: toast.sessionId, duration: toast.duration
                    ))
                }
                spy.mascotRequestedInputs.append(contentsOf: decision.mascotRequestedInputs)
            }
        )
        return AppRuntimeContext(
            mascot: MascotContext(
                place: { _, _ in "" },
                behavior: { family, priority, mode, _, _, _, ttl, dedupeKey in
                    let id = "behavior-\(spy.mascotBehaviorRequests.count)"
                    spy.mascotBehaviorRequests.append((id, family, priority, mode, ttl, dedupeKey))
                    return id
                },
                clear: { id in spy.clearedMascotRequestIds.append(id) },
                clearBehaviorByKey: { key, scope in
                    spy.clearedMascotBehaviorKeys.append((key, scope))
                }
            ),
            interactions: .noop,
            haptics: .noop,
            agent: agent
        )
    }

    /// Build a minimal ``AgentEvent`` for a given event type.
    private func makeEvent(
        type: HookEventType,
        sessionId: String = "test-session",
        cwd: String = "/projects/Test Project",
        reason: String? = nil,
        toolUseId: String? = nil,
        toolName: String? = nil
    ) -> AgentEvent {
        AgentEvent(
            hookEventName: type.rawValue,
            sessionId: sessionId,
            cwd: cwd,
            toolName: toolName,
            toolUseId: toolUseId,
            reason: reason
        )
    }

    // MARK: - Session memory lifecycle mapping

    func testSessionLifecycleMapping_recordsClaudeSpecificKinds() {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .sessionStart), context: ctx)
        app.handle(event: makeEvent(type: .userPromptSubmit), context: ctx)
        app.handle(event: makeEvent(type: .preToolUse, toolUseId: "tool-1", toolName: "Bash"), context: ctx)
        app.handle(event: makeEvent(type: .preCompact), context: ctx)
        app.handle(event: makeEvent(type: .postCompact), context: ctx)
        app.handle(event: makeEvent(type: .sessionEnd), context: ctx)

        // UserPromptSubmit now opens a running session immediately
        // (transcript-authoritative lifecycle), so it records a `.running`
        // before the PreToolUse `.running`.
        XCTAssertEqual(spy.recordedSessionEvents.map(\.kind), [
            .started,
            .running,
            .running,
            .compacting,
            .idle,
            .ended
        ])
    }

    func testUserPromptSubmit_marksSessionRunning() {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .userPromptSubmit), context: ctx)

        // The app records a running session; the mascot working behavior is now
        // derived from that phase by the Claude Code App, so the event handler
        // must NOT push an "activity" behavior request anymore.
        XCTAssertEqual(spy.recordedSessionEvents.map(\.kind), [.running])
        XCTAssertFalse(
            spy.mascotBehaviorRequests.contains { $0.dedupeKey == "session:test-session:activity" },
            "the event handler records facts; the App's retained controller owns activity requests"
        )
    }

    func testCleanupStale_runsOnlyOnSessionBoundaries() {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        for eventType in [
            HookEventType.userPromptSubmit,
            .preToolUse,
            .postToolUse,
            .permissionRequest,
            .preCompact,
            .postCompact,
            .stop
        ] {
            app.handle(event: makeEvent(type: eventType), context: ctx)
        }
        XCTAssertEqual(spy.cleanupStaleCount, 0)

        app.handle(event: makeEvent(type: .sessionStart), context: ctx)
        app.handle(event: makeEvent(type: .sessionEnd), context: ctx)

        XCTAssertEqual(spy.cleanupStaleCount, 2)
    }

    // MARK: - Stop clears active behavior requests

    func testStop_recordsIdlePhase() {
        // The handler records the fact. The App's retained session controller
        // observes it and clears that App's scoped activity request.
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .stop, reason: nil), context: ctx)

        XCTAssertEqual(spy.recordedSessionEvents.map(\.kind), [.idle])
        XCTAssertTrue(
            !spy.clearedMascotBehaviorKeys.contains { $0.key == "activity" },
            "the event handler must leave activity cleanup to the App's retained controller"
        )
    }

    // MARK: - Stop records tokens

    func testStop_recordsTokens() {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .stop), context: ctx)

        XCTAssertEqual(spy.recordedTokenEvents.count, 1,
                       "Stop should record token usage via context.tokens.record")
    }

    // MARK: - Stop (clean) shows toast

    func testStop_nonInterrupted_noPending_showsToast() {
        let spy = Spy()
        spy.hasActivePermissionRequestResult = false
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(
            event: makeEvent(type: .stop, sessionId: "s1", cwd: "/projects/MyApp", reason: nil),
            context: ctx
        )

        XCTAssertEqual(spy.toasts.count, 1, "A clean Stop with no pending should show a toast")
        let toast = spy.toasts[0]
        XCTAssertEqual(toast.title, "MyApp")
        XCTAssertEqual(toast.body, "Task completed")
        XCTAssertEqual(toast.category, .taskCompleted)
        XCTAssertEqual(toast.sessionId, "s1")
        XCTAssertEqual(toast.duration, 8)
    }

    func testStop_nonInterrupted_noPending_notifiesOverlay() {
        let spy = Spy()
        spy.hasActivePermissionRequestResult = false
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .stop, reason: nil), context: ctx)

        XCTAssertEqual(spy.mascotRequestedInputs.count, 1, "clean Stop should also publish mascot lifecycle output")
    }

    func testStop_interrupted_doesNotShowToast() {
        let spy = Spy()
        spy.hasActivePermissionRequestResult = false
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .stop, reason: "interrupted"), context: ctx)

        XCTAssertTrue(spy.toasts.isEmpty, "Interrupted Stop must not show a toast")
    }

    func testStop_hasPending_doesNotShowToast() {
        let spy = Spy()
        spy.hasActivePermissionRequestResult = true
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .stop, reason: nil), context: ctx)

        XCTAssertTrue(spy.toasts.isEmpty, "Stop with a pending permission card must not show a toast")
    }

    // MARK: - StopFailure

    func testStopFailure_recordsTokens() {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .stopFailure), context: ctx)

        XCTAssertEqual(spy.recordedTokenEvents.count, 1,
                       "StopFailure should record token usage via context.tokens.record")
    }

    func testStopFailureRequestsMascotErrorBehavior() throws {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .stopFailure), context: ctx)

        let request = try XCTUnwrap(spy.mascotRequestedInputs.first)
        XCTAssertEqual(request.family, .error)
        XCTAssertEqual(request.mode, .interrupt)
    }

    // MARK: - PreCompact requests waiting

    func testPreCompact_recordsCompactingPhase() {
        // The handler records .compacting. The App's retained controller turns
        // that fact into its scoped waiting request.
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .preCompact), context: ctx)

        XCTAssertEqual(spy.recordedSessionEvents.map(\.kind), [.compacting])
        XCTAssertTrue(
            !spy.mascotBehaviorRequests.contains { $0.dedupeKey == "session:test-session:activity" }
        )
    }

    func testPreCompact_doesNotShowToastOrRecordTokens() {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .preCompact), context: ctx)

        XCTAssertTrue(spy.toasts.isEmpty)
        XCTAssertTrue(spy.recordedTokenEvents.isEmpty)
    }

    // MARK: - PostCompact clears waiting

    func testPostCompact_recordsIdlePhase() {
        // preCompact -> .compacting, postCompact -> .idle (Claude policy). The
        // App's retained controller derives waiting then clears it; this event
        // handler emits only the authoritative phase facts.
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .preCompact), context: ctx)
        app.handle(event: makeEvent(type: .postCompact), context: ctx)

        XCTAssertEqual(spy.recordedSessionEvents.map(\.kind), [.compacting, .idle])
        XCTAssertTrue(
            !spy.mascotBehaviorRequests.contains { $0.dedupeKey == "session:test-session:activity" }
        )
        XCTAssertTrue(
            !spy.clearedMascotBehaviorKeys.contains { $0.key == "activity" }
        )
    }

    // MARK: - PostToolUse dismisses by tool-use ID

    func testPostToolUse_dismissesByToolUseId() {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)
        let event = makeEvent(type: .postToolUse, toolUseId: "call_abc123")

        app.handle(event: event, context: ctx)

        XCTAssertEqual(spy.dismissedByToolUseIds.count, 1)
        XCTAssertEqual(spy.dismissedByToolUseIds[0].toolUseId, "call_abc123")
    }

    // MARK: - PreToolUse caches tool-use ID

    func testPreToolUse_cachesToolUseId() {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)
        let event = makeEvent(type: .preToolUse, toolUseId: "call_xyz", toolName: "bash")

        app.handle(event: event, context: ctx)

        XCTAssertEqual(spy.cachedPreToolUses.count, 1)
        XCTAssertEqual(spy.cachedPreToolUses[0].toolUseId, "call_xyz")
        XCTAssertEqual(spy.cachedPreToolUses[0].toolName, "bash")
    }

    // MARK: - UserPromptSubmit dismisses toasts

    func testUserPromptSubmit_dismissesToastsForSession() {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)
        let sessionId = "prompt-session"

        app.handle(event: makeEvent(type: .userPromptSubmit, sessionId: sessionId), context: ctx)

        XCTAssertEqual(spy.dismissedToastSessions, [sessionId])
    }

    func testUserPromptSubmit_dismissesForAgent() {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)
        let sessionId = "prompt-session"

        app.handle(event: makeEvent(type: .userPromptSubmit, sessionId: sessionId), context: ctx)

        XCTAssertEqual(spy.dismissedForAgents.count, 1)
        XCTAssertEqual(spy.dismissedForAgents[0].sessionId, sessionId)
    }

    // MARK: - SessionEnd dismisses lingering permission cards

    func testSessionEnd_dismissesForAgent() {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)
        let sessionId = "ending-session"

        app.handle(event: makeEvent(type: .sessionEnd, sessionId: sessionId), context: ctx)

        XCTAssertEqual(spy.dismissedForAgents.count, 1,
                       "SessionEnd must dismiss lingering permission cards for the agent")
        XCTAssertEqual(spy.dismissedForAgents[0].sessionId, sessionId)
    }

    func testSessionEnd_doesNotShowToastOrRecordTokens() {
        let spy = Spy()
        let ctx = makeContext(spy: spy)
        let app = AgentSystemApp(spec: .claudeCode)

        app.handle(event: makeEvent(type: .sessionEnd), context: ctx)

        XCTAssertTrue(spy.toasts.isEmpty,
                      "SessionEnd must not show a toast")
        XCTAssertTrue(spy.recordedTokenEvents.isEmpty,
                      "SessionEnd must not record token usage")
    }
}
