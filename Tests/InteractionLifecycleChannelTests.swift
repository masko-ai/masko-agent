import XCTest
@testable import masko

@MainActor
final class InteractionLifecycleChannelTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var store: NotificationStore!

    override func setUp() async throws {
        sandbox = TestSandbox()
        store = NotificationStore(storageDirectory: sandbox.directory)
    }

    override func tearDown() async throws {
        store.stopTimers()
        store = nil
        sandbox.cleanup()
        sandbox = nil
    }

    func testActiveRequestsProjectStoreDisplayDetails() throws {
        let id = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))

        let display = try XCTUnwrap(store.activeInteractionDisplay(for: id))
        XCTAssertEqual(display.id, id)
        XCTAssertEqual(display.notification.id, id)
        XCTAssertEqual(store.activeRequestNotificationIds.count, 1)
        XCTAssertEqual(store.firstVisibleActiveRequestId, id)
    }

    func testVisibleQueriesHonorCollapsedState() throws {
        let first = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))
        let second = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))

        XCTAssertEqual(store.firstVisibleActiveRequestId, first)

        store.collapseInteraction(id: first)

        XCTAssertTrue(store.collapsed.contains(first))
        XCTAssertEqual(store.firstVisibleActiveRequestId, second)
        XCTAssertEqual(store.firstActiveRequestId, first)
    }

    func testDismissByToolUseIdRemovesTheMatchingRequest() throws {
        let lifecycle = store.controlInteractionLifecycle
        let sessionId = "session-\(UUID().uuidString)"
        let toolUseId = "tool-\(UUID().uuidString)"
        let event = EventFactory.makePermission(toolUseId: toolUseId, sessionId: sessionId)
        let id = try XCTUnwrap(store.controlInteractionChannel.add(event: event, transport: MockResponseTransport()))

        XCTAssertTrue(lifecycle.hasActiveInteraction(sessionId: sessionId))

        lifecycle.dismissByToolUseId(sessionId: sessionId, toolUseId: toolUseId)

        XCTAssertNil(store.activeInteractionDisplay(for: id))
        XCTAssertFalse(lifecycle.hasActiveInteraction(sessionId: sessionId))
    }
}
