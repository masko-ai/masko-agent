import Testing
@testable import masko

/// Tests the teardown contract of ``EventBus``.
///
/// Covered invariants:
/// - ``EventBus/stopAll()`` resumes any parked continuations so that
///   `await bus.interact(_:)` callers unblock and their Tasks do not leak.
@MainActor
struct EventBusLifecycleTests {

    // MARK: - Setup helper

    /// Builds an isolated bus with its own temp-directory NotificationStore.
    private func makeFixture() -> (
        bus: EventBus,
        notifications: NotificationStore,
        sessions: SessionStore,
        sandbox: TestSandbox
    ) {
        let sandbox = TestSandbox(label: "EventBusLifecycle")
        let notifications = NotificationStore(storageDirectory: sandbox.directory)
        let sessions = SessionStore()
        let bus = ControlSurfaceTestFactory.eventBus(notifications: notifications, sessions: sessions)
        return (bus, notifications, sessions, sandbox)
    }

    // MARK: - stopAll() resumes pending continuations (no task leaks)

    @Test func stopAllResumesPendingContinuations() async throws {
        let (bus, notifications, sessions, sandbox) = makeFixture()
        defer {
            notifications.stopTimers()
            sessions.stopTimers()
            sandbox.cleanup()
        }

        let transport = MockResponseTransport()
        let event = EventFactory.makePermission(toolName: "Bash")
        let interaction = testInteraction(event: event, transport: transport)

        // Start an interact() that will suspend waiting for a user decision.
        let task = Task { @MainActor in
            await bus.interact(interaction)
        }

        // One Task.yield() is enough: everything inside interact() before
        // withCheckedContinuation is synchronous, so after a single yield the
        // notification is already parked in pending and the continuation is
        // stored in pendingContinuations.
        await Task.yield()

        // stopAll() must resume every parked continuation so awaiting tasks unblock.
        bus.stopAll()
        await task.value  // must not hang
    }
}
