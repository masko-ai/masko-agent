import XCTest
@testable import masko

/// Tests that passive notification and session effects are explicit Control
/// submissions from app/runtime code.
///
/// Note: ``NotificationStore`` persists to disk, so these tests use
/// delta-based assertions or unique identifiers, staying isolated from
/// any pre-existing SQLite rows on disk.
@MainActor
final class NotificationsTests: XCTestCase {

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

    // MARK: - Notification history

    func testSingleNotificationLandsInHistory() {
        let marker = "unique-\(UUID().uuidString)"

        ControlSurfaceTestFactory.ingestNotification(body: marker, into: notifications)

        let found = notifications.notifications.contains { $0.body == marker }
        XCTAssertTrue(found, "Submitted notification should appear in history")
    }

    func testFiveNotificationsGrowHistory() {
        let markers = (0..<5).map { _ in "task-\(UUID().uuidString)" }
        for marker in markers {
            ControlSurfaceTestFactory.ingestNotification(
                body: marker,
                into: notifications
            )
        }

        for marker in markers {
            XCTAssertTrue(
                notifications.notifications.contains { $0.body == marker },
                "Notification \(marker) should appear in history"
            )
        }
    }

    func testSessionStoreRecordsExplicitSessionEvents() {
        let sessionA = "s-A-\(UUID().uuidString.prefix(6))"
        let sessionB = "s-B-\(UUID().uuidString.prefix(6))"

        sessions.recordSessionEvent(AgentSessionEvent(
            sessionId: String(sessionA),
            kind: .started,
            projectDir: "/tmp/a",
            source: .claudeCode,
            occurredAt: Date()
        ))
        sessions.recordSessionEvent(AgentSessionEvent(
            sessionId: String(sessionB),
            kind: .started,
            projectDir: "/tmp/b",
            source: .codex,
            occurredAt: Date()
        ))

        XCTAssertNotNil(sessions.sessions.first(where: { $0.id == sessionA }))
        XCTAssertNotNil(sessions.sessions.first(where: { $0.id == sessionB }))
    }

    // MARK: - Active events (add path)

    func testDedupByToolUseId() {
        let toolUseId = "call-dedup-\(UUID().uuidString.prefix(8))"
        let sharedSession = "dedup-session-\(UUID().uuidString.prefix(8))"
        let transport1 = MockResponseTransport()
        let transport2 = MockResponseTransport()
        let baselinePending = notifications.pending.count

        notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(toolUseId: toolUseId, sessionId: sharedSession),
            transport: transport1
        )
        XCTAssertEqual(notifications.pending.count, baselinePending + 1)

        // Second add with the same (sessionId, toolUseId) pair triggers
        // the dedup check in InteractionChannel.
        notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(toolUseId: toolUseId, sessionId: sharedSession),
            transport: transport2
        )
        XCTAssertEqual(
            notifications.pending.count,
            baselinePending + 1,
            "Second add should have been dropped by dedup"
        )
    }

    func testDedupByCanonicalInputSignature() {
        // Same sessionId + toolName + toolInput but no toolUseId falls
        // back to canonical input signature matching.
        let sharedSession = "sig-\(UUID().uuidString.prefix(8))"
        let cmd = "echo \(UUID().uuidString)"
        let t1 = MockResponseTransport()
        let t2 = MockResponseTransport()
        let baselinePending = notifications.pending.count

        notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(toolName: "Bash", command: cmd, toolUseId: nil, sessionId: sharedSession),
            transport: t1
        )
        XCTAssertEqual(notifications.pending.count, baselinePending + 1)

        notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(toolName: "Bash", command: cmd, toolUseId: nil, sessionId: sharedSession),
            transport: t2
        )
        XCTAssertEqual(notifications.pending.count, baselinePending + 1)
    }
}
