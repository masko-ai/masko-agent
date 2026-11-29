import Foundation
import Testing
@testable import masko

/// Supplements ``InteractionTests`` (XCTest) with Swift Testing coverage for
/// two interact() paths that are not exercised there:
///
/// 1. **Dedup fast-path**: when ``InteractionChannel/add(request:transport:)``
///    returns nil (duplicate toolUseId), ``EventBus/interact(_:)`` immediately
///    resumes its continuation and returns without parking a new pending entry.
///    The second transport's ``ResponseTransport/resolveDuplicateInteraction()``
///    is called — which sends `.deny` for permission-capable transports.
///
/// 2. **onInteraction hook**: the bus fires ``EventBus/onInteraction`` exactly
///    once per interact() call, synchronously before the continuation suspends.
///
/// Tests that overlap with InteractionTests (allow, deny, feedback, concurrent
/// resolves, remote close) are intentionally NOT duplicated here.
@MainActor
struct EventBusInteractTests {

    // MARK: - Setup helper

    private func makeFixture() -> (
        bus: EventBus,
        notifications: NotificationStore,
        sessions: SessionStore,
        sandbox: TestSandbox
    ) {
        let sandbox = TestSandbox(label: "EventBusInteract")
        let notifications = NotificationStore(storageDirectory: sandbox.directory)
        let sessions = SessionStore()
        let bus = ControlSurfaceTestFactory.eventBus(notifications: notifications, sessions: sessions)
        return (bus, notifications, sessions, sandbox)
    }

    /// Wait for `notifications.pending` to become non-empty by yielding the
    /// actor cooperatively (no sleep). Yields up to `maxYields` times.
    private func waitForPending(
        _ notifications: NotificationStore,
        maxYields: Int = 100
    ) async {
        var attempts = 0
        while notifications.pending.isEmpty && attempts < maxYields {
            await Task.yield()
            attempts += 1
        }
    }

    // MARK: - 1. Dedup: second interact() with same sessionId+toolUseId resolves immediately

    @Test func secondInteractWithSameToolUseIdResolvesImmediately() async throws {
        let (bus, notifications, sessions, sandbox) = makeFixture()
        defer {
            notifications.stopTimers()
            sessions.stopTimers()
            sandbox.cleanup()
        }

        // Shared identifiers that will trigger interaction admission dedup.
        let sessionId = "dedup-session-\(UUID().uuidString)"
        let toolUseId = "dedup-call-\(UUID().uuidString)"

        // First interaction — parks in pending (stays suspended until resolved).
        let event1 = EventFactory.makePermission(toolUseId: toolUseId, sessionId: sessionId)
        let transport1 = MockResponseTransport()
        let task1 = Task { @MainActor in
            await bus.interact(testInteraction(event: event1, transport: transport1))
        }

        // The continuation and the agentEvents entry are written synchronously
        // inside withCheckedContinuation — guaranteed to exist after one yield.
        // We additionally wait for notifications.pending to reflect the channel write
        // because NotificationStore.reload() may be async.
        await Task.yield()
        await waitForPending(notifications)
        let pendingAfterFirst = notifications.pending.count
        #expect(pendingAfterFirst > 0,
                "First interact() must park in pending so dedup has something to compare against")

        // Second event — same sessionId + toolUseId.
        // InteractionArbiter matches on toolUseId, so the channel returns nil
        // → bus immediately resumes the continuation → interact() returns.
        let event2 = EventFactory.makePermission(toolUseId: toolUseId, sessionId: sessionId)
        let transport2 = MockResponseTransport()
        await bus.interact(testInteraction(event: event2, transport: transport2))
        // Reaching this line proves interact() returned — the dedup fast-path fired.

        // resolveDuplicateInteraction() dispatches sendDecision via Task { @MainActor in }.
        // One more yield lets that Task settle before we assert.
        await Task.yield()
        #expect(transport2.decisionCalls == [.deny],
                "Duplicate transport must receive .deny from resolveDuplicateInteraction()")

        // Pending count must be unchanged — the second event was not added.
        #expect(notifications.pending.count == pendingAfterFirst,
                "Deduped interact() must not grow the pending list")

        // Clean up: use stopAll() to resume the parked continuation in task1.
        bus.stopAll()
        await task1.value
    }

    // MARK: - 2. onInteraction hook fires once per interact() call

    @Test func onInteractionHookFiresOncePerInteract() async throws {
        let (bus, notifications, sessions, sandbox) = makeFixture()
        defer {
            notifications.stopTimers()
            sessions.stopTimers()
            sandbox.cleanup()
        }

        var hookCallCount = 0
        bus.onInteraction = { _ in hookCallCount += 1 }

        let transport = MockResponseTransport()
        let event = EventFactory.makePermission(toolName: "Bash")
        let task = Task { @MainActor in
            await bus.interact(testInteraction(event: event, transport: transport))
        }

        // Yield so interact() runs up to withCheckedContinuation.
        // onInteraction fires synchronously before withCheckedContinuation, so
        // one yield is sufficient to guarantee hookCallCount is settled.
        await Task.yield()
        #expect(hookCallCount == 1, "onInteraction must fire exactly once per interact() call")

        // Clean up: stopAll() resumes the parked continuation so task unblocks.
        bus.stopAll()
        await task.value
    }
}
