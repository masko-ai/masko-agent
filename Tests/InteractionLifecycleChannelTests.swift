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

    func testAsksStaySeparateFromActiveRequests() throws {
        let askId = try XCTUnwrap(store.controlInteractionChannel.addAsk(
            pluginId: "test.plugin",
            title: "Pick",
            options: [AskOption(label: "yes", description: nil)],
            transport: MockResponseTransport()
        ))

        XCTAssertNil(store.activeInteractionDisplay(for: askId))
        XCTAssertEqual(store.activeRequestNotificationIds.count, 0)
        XCTAssertEqual(store.askDisplay(for: askId)?.id, askId)
        XCTAssertEqual(store.firstAskId, askId)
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

        XCTAssertTrue(store.collapsedIDs.contains(first))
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

    func testDismissForSessionRemovesEveryRequestOfThatSession() throws {
        let lifecycle = store.controlInteractionLifecycle
        let sessionId = "session-\(UUID().uuidString)"
        let first = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(toolUseId: "tool-a", sessionId: sessionId),
            transport: MockResponseTransport()
        ))
        let second = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(toolUseId: "tool-b", sessionId: sessionId),
            transport: MockResponseTransport()
        ))
        let other = try XCTUnwrap(store.controlInteractionChannel.add(
            event: EventFactory.makePermission(toolUseId: "tool-c", sessionId: "session-other"),
            transport: MockResponseTransport()
        ))

        lifecycle.dismissForSession(sessionId)

        XCTAssertNil(store.activeInteractionDisplay(for: first))
        XCTAssertNil(store.activeInteractionDisplay(for: second))
        XCTAssertNotNil(store.activeInteractionDisplay(for: other))
        XCTAssertFalse(lifecycle.hasActiveInteraction(sessionId: sessionId))
    }
}
