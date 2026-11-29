import XCTest
@testable import masko

/// Full-flow test — no UI clicks, no app launch, no TCP — that
/// replays a realistic Claude Code session through the entire
/// pipeline and asserts the mascot's pose timeline.
///
/// The chain exercised:
/// ```
/// fixture JSON
///   → AgentEvent
///   → ConnectorRegistry
///   → the Claude Code AgentSystemApp
///   → EventBus.interact when an active prompt needs a continuation
///   → NotificationStore / SessionStore via app control APIs
///   → context.mascot requested inputs
///   → MascotInputArbiter / MascotInputChannel resolved inputs
///   → AppStoreEnvironmentInputCoordinator
///   → MascotPlayerRuntime.setResolvedInputs(...) → the player
///   → the values the player holds
///   → MascotTimeline.entries
/// ```
///
/// Uses the Otto fixture canvas in
/// `Tests/Fixtures/mascots/otto/canvas.json`.
@MainActor
final class FullFlowMascotTests: XCTestCase {

    /// Shared across SessionStart / PreToolUse / PermissionRequest /
    /// Stop events the flow tests publish so the app records one coherent
    /// session end-to-end. Matches the session_id in the
    /// v2.1.114 `session-start.json` / `pre-tool-use.json` /
    /// `permission-bash.json` fixtures. (The separate `stop.json`
    /// fixture is from an unrelated real capture with a different
    /// session_id — the flow tests synthesize a Stop for this session
    /// via `stopForFlowSession()` below.)
    private let sessionId = "691f6a02-c471-479d-9671-200bddbf7e38"

    private var harness: E2EHarness!
    private var timeline: MascotTimeline!

    override func setUp() async throws {
        harness = E2EHarness()
        timeline = try MascotTimeline(
            harness: harness,
            canvasFixture: "mascots/otto/canvas.json"
        )
    }

    override func tearDown() async throws {
        harness.shutdown()
        harness = nil
        timeline = nil
    }

    /// Build a Stop event whose session_id matches the rest of the
    /// flow fixtures so the app session control flips the phase to `.idle`
    /// on the same session SessionStart / PreToolUse populated.
    private func stopForFlowSession() -> AgentEvent {
        AgentEvent(
            hookEventName: "Stop",
            sessionId: sessionId,
            cwd: "/Users/test/projects/masko",
            stopHookActive: false,
            lastAssistantMessage: "Done. Committed the fix and pushed the branch."
        )
    }

    // MARK: - The big one: realistic session timeline

    /// Replays a full Claude Code session end-to-end:
    ///
    /// 1. `SessionStart` (compaction continuation) — flips `isWorking` true,
    ///    mascot should move to `watching`.
    /// 2. `PreToolUse` — cached by the store but does not change the timeline
    ///    (telemetry event).
    /// 3. `PermissionRequest` (Bash) — active interaction, `isAlert` flips
    ///    true, mascot preempts to `alert`.
    /// 4. `resolve(.allow)` — the permission clears, `isAlert` flips false,
    ///    mascot returns to `watching` (session is still running).
    /// 5. `Stop` — session flips to idle, `isWorking` false, mascot moves
    ///    to `celebrating` and then `idle`.
    func testFullClaudeSessionDrivesMascotThroughExpectedTimeline() async throws {
        let transport = MockResponseTransport()

        // 1. SessionStart — session becomes active, isWorking flips true.
        _ = try harness.replayEvent(fixture: "claude-code/v2.1.114/session-start.json")
        timeline.mark("after:SessionStart")

        // 2. PreToolUse — telemetry, mascot state unchanged.
        _ = try harness.replayEvent(fixture: "claude-code/v2.1.114/pre-tool-use.json")
        timeline.mark("after:PreToolUse")

        // 3. PermissionRequest — active interaction, isAlert flips true.
        guard let (task, id) = try await harness.replayActive(
            fixture: "claude-code/v2.1.114/permission-bash.json",
            transport: transport
        ) else {
            XCTFail("PermissionRequest did not land in pending")
            return
        }
        timeline.mark("after:PermissionRequest.pending")

        // 4. User resolves through the control response resolver.
        harness.notifications.controlResponseResolver.resolve(id: id, kind: .decision(.allow, isExpired: false))
        await task.value
        timeline.mark("after:resolve.allow")

        // 5. Stop — session flips to idle. Use a Stop with the shared
        //    session_id so the phase actually flips for this flow.
        harness.publishEvent(stopForFlowSession())
        timeline.mark("after:Stop")

        // The path is the authoritative assertion. Print it on failure
        // so the timeline is visible.
        let expected = ["idle", "watching", "alert", "watching", "idle"]
        XCTAssertEqual(
            timeline.pathSimplified,
            expected,
            "Mascot did not follow the expected pose timeline.\n"
            + "Got: \(timeline.pathSimplified)\n"
            + "Full entries:\n" + timeline.entries.map { "  \($0)" }.joined(separator: "\n")
        )

        // Transport round-trip sanity.
        XCTAssertEqual(transport.decisionCalls, [.allow])
    }

    // MARK: - Alert preempts watching when a permission arrives mid-session

    func testPermissionDuringActiveSessionPreemptsWatching() async throws {
        // SessionStart creates the session in phase=.idle. It takes a
        // working event (PreToolUse / UserPromptSubmit / PermissionRequest)
        // to flip to .running and drive isWorking=true.
        _ = try harness.replayEvent(fixture: "claude-code/v2.1.114/session-start.json")
        _ = try harness.replayEvent(fixture: "claude-code/v2.1.114/pre-tool-use.json")
        XCTAssertEqual(timeline.currentNodeId, "watching", "Active session should put mascot in watching")

        let transport = MockResponseTransport()
        guard let (task, id) = try await harness.replayActive(
            fixture: "claude-code/v2.1.114/permission-bash.json",
            transport: transport
        ) else { XCTFail("no pending"); return }

        // bus.interact fires onInteraction BEFORE notifications.controlInteractionChannel.add()
        // runs (the store write is inside the awaited continuation).
        // Snapshot after the event is actually in pending.
        timeline.mark("after:PermissionRequest.pending")
        XCTAssertEqual(
            timeline.currentNodeId,
            "alert",
            "Pending permission should preempt watching and move to alert"
        )

        harness.notifications.controlResponseResolver.resolve(id: id, kind: .decision(.deny, isExpired: false))
        await task.value
        timeline.mark("after:resolve.deny")

        XCTAssertEqual(
            timeline.currentNodeId,
            "watching",
            "After deny, session is still active so mascot returns to watching"
        )
    }

    // MARK: - Passive-only timeline (no permissions)

    func testPassiveOnlySessionSkipsAlert() throws {
        _ = try harness.replayEvent(fixture: "claude-code/v2.1.114/session-start.json")
        timeline.mark("after:SessionStart")
        _ = try harness.replayEvent(fixture: "claude-code/v2.1.114/pre-tool-use.json")
        timeline.mark("after:PreToolUse")
        harness.publishEvent(stopForFlowSession())
        timeline.mark("after:Stop")

        XCTAssertFalse(
            timeline.pathSimplified.contains("alert"),
            "A session with no permissions should never enter alert."
        )
        XCTAssertTrue(
            timeline.pathSimplified.contains("watching"),
            "An active session should pass through watching."
        )
    }

    // MARK: - Allow-resolved permission with still-running session returns to watching

    /// Verifies that resolving a permission with `.allow` while the session is
    /// still active (no Stop event) returns the mascot to `watching` rather than
    /// `idle`. The `alert → watching` canvas edge requires both
    /// `behavior::attention == false` AND `behavior::working == true`, so this test
    /// confirms that the allow path correctly satisfies both conditions.
    ///
    /// Complements ``testPermissionDuringActiveSessionPreemptsWatching`` (which
    /// covers the `.deny` path) and
    /// ``testFullClaudeSessionDrivesMascotThroughExpectedTimeline`` (which fires
    /// a Stop immediately after allow, masking the intermediate watching state).
    func testPermissionAllowedWithRunningSessionReturnsMascotToWatching() async throws {
        let transport = MockResponseTransport()

        // 1. Establish an active, running session — mascot reaches watching.
        _ = try harness.replayEvent(fixture: "claude-code/v2.1.114/session-start.json")
        _ = try harness.replayEvent(fixture: "claude-code/v2.1.114/pre-tool-use.json")
        XCTAssertEqual(
            timeline.currentNodeId,
            "watching",
            "Active session must put mascot in watching before permission arrives"
        )

        // 2. PermissionRequest arrives — mascot preempts to alert.
        guard let (task, id) = try await harness.replayActive(
            fixture: "claude-code/v2.1.114/permission-bash.json",
            transport: transport
        ) else {
            XCTFail("PermissionRequest did not land in pending")
            return
        }
        timeline.mark("after:PermissionRequest.pending")
        XCTAssertEqual(
            timeline.currentNodeId,
            "alert",
            "Pending permission must preempt watching and drive mascot to alert"
        )

        // 3. User allows the permission. Session is still active — no Stop fired.
        harness.notifications.controlResponseResolver.resolve(id: id, kind: .decision(.allow, isExpired: false))
        await task.value
        timeline.mark("after:resolve.allow")

        // 4. Alert clears; session still running → mascot returns to watching.
        XCTAssertEqual(
            timeline.currentNodeId,
            "watching",
            "After allow, session is still running — mascot must return to watching, not idle"
        )
        XCTAssertTrue(
            harness.hasRunningAgentSession,
            "Session must still be in running phase (no Stop event was fired)"
        )
        XCTAssertFalse(
            harness.agentNeedsAttention,
            "agentNeedsAttention must clear once the permission is resolved"
        )
        XCTAssertEqual(transport.decisionCalls, [.allow])
    }

    // MARK: - Unresolved permission keeps mascot in alert indefinitely

    func testUnresolvedPermissionKeepsMascotInAlert() async throws {
        _ = try harness.replayEvent(fixture: "claude-code/v2.1.114/session-start.json")
        _ = try harness.replayEvent(fixture: "claude-code/v2.1.114/pre-tool-use.json")

        let transport = MockResponseTransport()
        guard let (task, _) = try await harness.replayActive(
            fixture: "claude-code/v2.1.114/permission-bash.json",
            transport: transport
        ) else { XCTFail("no pending"); return }

        // Fire a few more passive events — the mascot must stay in alert
        // until the user actually resolves the pending permission.
        _ = try harness.replayEvent(fixture: "claude-code/v2.1.114/pre-tool-use.json")
        timeline.mark("after:extra.PreToolUse")

        XCTAssertEqual(timeline.currentNodeId, "alert")

        task.cancel()
    }
}
