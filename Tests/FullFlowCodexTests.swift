import Foundation
import Testing
@testable import masko

/// Full-flow tests for Codex-sourced events through the mascot state machine.
///
/// Uses hand-constructed ``AgentEvent``s tagged with `source: "codex"` rather
/// than ``CodexSource`` / ``CodexSessionMonitor``. CodexSource requires
/// ``CodexSessionMonitor`` to tail live `~/.codex/sessions/*.jsonl` files —
/// an environment dependency that cannot be satisfied in CI without a real
/// Codex session on disk. ``CodexEventMapper`` itself is a pure static function
/// (no file I/O) and could be used to build events from JSONL strings, but
/// hand-constructing events via ``AgentEvent``'s designated init is simpler
/// and produces identical shapes for the pipeline steps under test.
///
/// Pipeline exercised (identical to ``FullFlowMascotTests``):
/// ```
/// hand-built AgentEvent (source = "codex")
///   → ConnectorRegistry
///   → the Codex AgentSystemApp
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
/// Canvas used: `Tests/Fixtures/mascots/otto/canvas.json`
/// Nodes: idle → watching (behavior::working) → alert (behavior::attention)
@MainActor
struct FullFlowCodexTests {

    // MARK: - Setup helper

    private func makeFixture() throws -> (
        harness: E2EHarness,
        timeline: MascotTimeline
    ) {
        let harness = E2EHarness()
        let timeline = try MascotTimeline(
            harness: harness,
            canvasFixture: "mascots/otto/canvas.json"
        )
        return (harness, timeline)
    }

    /// Yield the actor cooperatively until `notifications.pending` is non-empty
    /// or the yield budget is exhausted. No sleep — just cooperative suspension.
    private func waitForPending(
        _ notifications: NotificationStore,
        maxYields: Int = 200
    ) async {
        var attempts = 0
        while notifications.pending.isEmpty && attempts < maxYields {
            await Task.yield()
            attempts += 1
        }
    }

    // MARK: - 1. Codex SessionStart registers the session and is captured in the timeline

    @Test func codexSessionStartIsRecordedInSessionStore() throws {
        let (harness, timeline) = try makeFixture()
        defer { harness.shutdown() }

        let sid = "codex-start-\(UUID().uuidString)"
        harness.publishEvent(
            AgentEvent(
                hookEventName: "SessionStart",
                sessionId: sid,
                cwd: "/tmp/codex-project",
                source: "codex-cli"
            )
        )
        timeline.mark("after:codex.SessionStart")

        #expect(
            harness.sessions.activeSessions.contains { $0.id == sid },
            "Codex SessionStart must register an active session in SessionStore"
        )
        // Timeline must have advanced past the opening 'start' entry.
        #expect(
            timeline.entries.count >= 2,
            "Timeline must record at least the opening anchor and the SessionStart step"
        )
    }

    // MARK: - 2. Codex PreToolUse flips the session to running → mascot reaches watching

    @Test func codexPreToolUseFlipsMascotToWatching() throws {
        let (harness, timeline) = try makeFixture()
        defer { harness.shutdown() }

        let sid = "codex-tooluse-\(UUID().uuidString)"

        harness.publishEvent(EventFactory.makeSessionStart(sourceId: "codex", sessionId: sid))
        timeline.mark("after:codex.SessionStart")
        #expect(
            timeline.currentNodeId == "idle",
            "SessionStart alone sets phase to .idle — mascot must stay idle"
        )
        #expect(
            !harness.hasRunningAgentSession,
            "hasRunningAgentSession must be false immediately after SessionStart"
        )

        harness.publishEvent(
            EventFactory.makePreToolUse(
                sourceId: "codex",
                toolUseId: "tu-codex-\(UUID().uuidString)",
                sessionId: sid
            )
        )
        timeline.mark("after:codex.PreToolUse")

        #expect(
            harness.hasRunningAgentSession,
            "PreToolUse must flip the Codex session phase to .running"
        )
        #expect(
            timeline.currentNodeId == "watching",
            "A running Codex session must drive the mascot to the watching node"
        )
    }

    // MARK: - 3. Codex PermissionRequest → mascot transitions to alert

    /// Verifies the full alert path for a Codex-originated permission request:
    /// session running → permission arrives → agentNeedsAttention flips → mascot enters alert.
    @Test func codexPermissionRequestFlipsMascotToAlert() async throws {
        let (harness, timeline) = try makeFixture()
        defer { harness.shutdown() }

        let sid = "codex-perm-\(UUID().uuidString)"
        let transport = MockResponseTransport()

        // Establish a working session so the mascot is in 'watching'.
        harness.publishEvent(EventFactory.makeSessionStart(sourceId: "codex", sessionId: sid))
        harness.publishEvent(
            EventFactory.makePreToolUse(
                sourceId: "codex",
                toolUseId: "tu-codex-pre-\(UUID().uuidString)",
                sessionId: sid
            )
        )
        timeline.mark("after:codex.PreToolUse")
        #expect(timeline.currentNodeId == "watching",
                "Baseline: running Codex session must put mascot in watching")

        // Issue a Codex permission request (e.g. exec_approval_request shape).
        let permEvent = EventFactory.makePermission(sourceId: "codex", sessionId: sid)
        guard let (task, _) = await harness.publishActive(permEvent, transport: transport) else {
            Issue.record("Codex PermissionRequest did not land in pending")
            return
        }

        // Wait for the store to surface the notification in pending.
        // Uses Task.yield() loops — no sleep.
        await waitForPending(harness.notifications)
        timeline.mark("after:codex.PermissionRequest.pending")

        #expect(
            !harness.notifications.pending.isEmpty,
            "Codex PermissionRequest must create a pending notification in the store"
        )
        #expect(
            harness.agentNeedsAttention,
            "agentNeedsAttention must be true while a Codex permission is pending"
        )
        #expect(
            timeline.currentNodeId == "alert",
            "A pending Codex permission must drive the mascot from watching to alert"
        )

        // Resolve the permission to unblock the interact() continuation.
        let pendingId = try #require(
            harness.notifications.pending.first?.id,
            "pending must be non-empty after waitForPending"
        )
        harness.notifications.controlResponseResolver.resolve(id: pendingId, kind: .decision(.allow, isExpired: false))
        await task.value
    }
}
