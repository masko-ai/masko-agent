import XCTest
@testable import masko

/// Tests the full active-notification pipeline: ``EventBus/interact(_:)``
/// suspends, the user simulates a click by calling one of the resolve
/// methods on ``NotificationStore``, the ``MockResponseTransport`` records
/// which dispatch method fired, and the continuation resumes.
///
/// These tests prove the contract between the UI layer and the store
/// without driving SwiftUI views.
@MainActor
final class InteractionTests: XCTestCase {

    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!
    private var sessions: SessionStore!
    private var bus: EventBus!

    override func setUp() async throws {
        sandbox = TestSandbox()
        notifications = NotificationStore(storageDirectory: sandbox.directory)
        sessions = SessionStore()
        bus = ControlSurfaceTestFactory.eventBus(notifications: notifications, sessions: sessions)
    }

    override func tearDown() async throws {
        notifications.stopTimers()
        sessions.stopTimers()
        notifications = nil
        sessions = nil
        bus = nil
        sandbox.cleanup()
        sandbox = nil
    }

    // MARK: - Helpers

    /// Launches `bus.interact(...)` in a Task and waits until the
    /// notification is parked in `pending`. Returns the task and the
    /// notification id so the test can drive a resolve call.
    private func issueInteraction(
        event: AgentEvent,
        transport: MockResponseTransport
    ) async -> (Task<Void, Never>, UUID)? {
        let interaction = testInteraction(event: event, transport: transport)
        let task = Task { @MainActor in
            await self.bus.interact(interaction)
        }

        // Wait up to 500ms for the notification to land in pending.
        // Match on either the permission payload's eventId or, for
        // elicitation events, the payload's sessionId.
        for _ in 0..<500 {
            if let msg = self.matchPending(for: event) {
                return (task, msg.id)
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        task.cancel()
        XCTFail("Interaction never landed in pending - likely dedup dropped the event")
        return nil
    }

    private func matchPending(for event: AgentEvent) -> NotificationMessage? {
        notifications.pending.first { msg in
            if let id = msg.decode(ClaudePermissionPayload.self)?.eventId, id == event.id {
                return true
            }
            if let sid = msg.decode(ClaudeElicitationPayload.self)?.sessionId,
               sid == event.sessionId {
                return true
            }
            return false
        }
    }

    // MARK: - 1. Allow path

    func testUserClicksAllow() async throws {
        let transport = MockResponseTransport()
        guard let (task, id) = await issueInteraction(event: EventFactory.makePermission(), transport: transport) else { return }

        notifications.controlResponseResolver.resolve(id: id, kind: .decision(.allow, isExpired: false))
        await task.value

        XCTAssertEqual(transport.decisionCalls, [.allow])
        XCTAssertEqual(transport.updatedInputCalls.count, 0)
        XCTAssertEqual(transport.cancelCount, 0)
        XCTAssertTrue(notifications.pending.isEmpty)
    }

    // MARK: - 2. Deny path

    func testUserClicksDeny() async throws {
        let transport = MockResponseTransport()
        guard let (task, id) = await issueInteraction(event: EventFactory.makePermission(), transport: transport) else { return }

        notifications.controlResponseResolver.resolve(id: id, kind: .decision(.deny, isExpired: false))
        await task.value

        XCTAssertEqual(transport.decisionCalls, [.deny])
        XCTAssertTrue(notifications.pending.isEmpty)
    }

    // MARK: - 3. Feedback text (plan mode)

    func testUserSubmitsFeedback() async throws {
        let transport = MockResponseTransport()
        guard let (task, id) = await issueInteraction(event: EventFactory.makePermission(), transport: transport) else { return }

        notifications.controlResponseResolver.resolve(id: id, kind: .feedback("Use a different approach"))
        await task.value

        XCTAssertEqual(transport.updatedInputCalls.count, 1)
        let payload = try XCTUnwrap(transport.updatedInputCalls.first)
        XCTAssertEqual(payload["userFeedback"] as? String, "Use a different approach")
        XCTAssertTrue(notifications.pending.isEmpty)
    }

    // MARK: - 4. Answers dict (question mode)

    func testUserSubmitsAnswers() async throws {
        let transport = MockResponseTransport()
        let event = EventFactory.makeAskQuestion(question: "Which branch?", options: ["main", "dev"])
        guard let (task, id) = await issueInteraction(event: event, transport: transport) else { return }

        notifications.controlResponseResolver.resolve(id: id, kind: .answers(["Which branch?": "dev"]))
        await task.value

        XCTAssertEqual(transport.updatedInputCalls.count, 1)
        let payload = try XCTUnwrap(transport.updatedInputCalls.first)
        let answers = try XCTUnwrap(payload["answers"] as? [String: String])
        XCTAssertEqual(answers["Which branch?"], "dev")
    }

    // MARK: - 5. Updated permissions (Rules button)

    func testUserClicksRules() async throws {
        let transport = MockResponseTransport()
        guard let (task, id) = await issueInteraction(event: EventFactory.makePermission(), transport: transport) else { return }

        let rule = PermissionSuggestion(
            type: "addRules",
            destination: "session",
            behavior: "allow",
            rules: [["toolName": "Bash", "ruleContent": "echo *"]],
            mode: nil
        )
        notifications.controlResponseResolver.resolve(id: id, kind: .permissions([rule]))
        await task.value

        XCTAssertEqual(transport.updatedPermissionCalls.count, 1)
        XCTAssertEqual(transport.decisionCalls.count, 0)
    }

    // MARK: - 6. Remote close cancels pending

    func testTransportRemoteCloseCancelsPending() async throws {
        let transport = MockResponseTransport()
        guard let (task, _) = await issueInteraction(event: EventFactory.makePermission(), transport: transport) else { return }

        transport.simulateRemoteClose()
        // InteractionResolutionChannel.silentRemove runs asynchronously via the
        // onRemoteClose handler. Wait up to ~3s for pending to drain.
        for _ in 0..<150 {
            if notifications.pending.isEmpty { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        task.cancel()

        XCTAssertTrue(notifications.pending.isEmpty)
    }

    // MARK: - 7. Idempotent resolve

    func testResolvingTwiceIsNoop() async throws {
        let transport = MockResponseTransport()
        guard let (task, id) = await issueInteraction(event: EventFactory.makePermission(), transport: transport) else { return }

        notifications.controlResponseResolver.resolve(id: id, kind: .decision(.allow, isExpired: false))
        notifications.controlResponseResolver.resolve(id: id, kind: .decision(.deny, isExpired: false)) // second call
        await task.value

        // Only the first resolve call should have fired the transport —
        // the second resolve finds no transport in the map and no-ops.
        XCTAssertEqual(transport.decisionCalls, [.allow])
    }

    // MARK: - 8. Unknown id is a no-op

    func testResolvingUnknownIdIsNoop() {
        let transport = MockResponseTransport()
        notifications.controlResponseResolver.resolve(id: UUID(), kind: .decision(.allow, isExpired: false))
        XCTAssertEqual(transport.decisionCalls.count, 0)
    }

    // MARK: - 9. Concurrent permissions resolve independently

    func testConcurrentPermissionsResolveIndependently() async throws {
        let t1 = MockResponseTransport()
        let t2 = MockResponseTransport()
        let t3 = MockResponseTransport()

        let baselinePending = notifications.pending.count

        guard let (task1, id1) = await issueInteraction(
            event: EventFactory.makePermission(toolName: "Bash", toolUseId: "call-1"),
            transport: t1
        ) else { return }
        guard let (task2, id2) = await issueInteraction(
            event: EventFactory.makePermission(toolName: "Network", toolUseId: "call-2"),
            transport: t2
        ) else { return }
        guard let (task3, id3) = await issueInteraction(
            event: EventFactory.makePermission(toolName: "Filesystem", toolUseId: "call-3"),
            transport: t3
        ) else { return }

        XCTAssertEqual(notifications.pending.count, baselinePending + 3)

        notifications.controlResponseResolver.resolve(id: id2, kind: .decision(.deny, isExpired: false))
        notifications.controlResponseResolver.resolve(id: id1, kind: .decision(.allow, isExpired: false))
        notifications.controlResponseResolver.resolve(id: id3, kind: .decision(.allow, isExpired: false))

        await task1.value
        await task2.value
        await task3.value

        XCTAssertEqual(t1.decisionCalls, [.allow])
        XCTAssertEqual(t2.decisionCalls, [.deny])
        XCTAssertEqual(t3.decisionCalls, [.allow])
        XCTAssertEqual(notifications.pending.count, baselinePending)
    }

    // MARK: - 10. Pending count reflects bus activity

    func testPendingCountReflectsBusActivity() async throws {
        let baseline = notifications.pending.count

        let t1 = MockResponseTransport()
        guard let (task1, id1) = await issueInteraction(
            event: EventFactory.makePermission(toolName: "Bash", toolUseId: "call-A"),
            transport: t1
        ) else { return }
        XCTAssertEqual(notifications.pending.count, baseline + 1)

        notifications.controlResponseResolver.resolve(id: id1, kind: .decision(.allow, isExpired: false))
        await task1.value

        XCTAssertEqual(notifications.pending.count, baseline)
    }
}
