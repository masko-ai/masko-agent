import XCTest
@testable import masko

@MainActor
final class NotificationChannelTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var store: NotificationStore!
    private var surface: NotificationChannel!

    override func setUp() {
        super.setUp()
        sandbox = TestSandbox()
        store = NotificationStore(storageDirectory: sandbox.directory)
        surface = store.controlNotificationChannel
    }

    override func tearDown() {
        store.stopTimers()
        sandbox.cleanup()
        surface = nil
        store = nil
        sandbox = nil
        super.tearDown()
    }

    func testShowToastReachesTheStore() {
        let baseline = store.toasts.count

        surface.showToast(
            title: "Done",
            body: "Complete",
            category: .pluginNotification,
            sessionId: "session-control-toast",
            duration: 60
        )

        XCTAssertEqual(store.toasts.count, baseline + 1)
        XCTAssertEqual(store.orderedToasts.first?.notification.title, "Done")
    }

    func testShowToastPreservesRendererPayload() throws {
        let payload = try XCTUnwrap("{\"ok\":true}".data(using: .utf8))

        surface.showToast(
            title: "Plugin",
            body: nil,
            category: .pluginNotification,
            sourceId: "test.plugin",
            payloadType: "custom.renderer",
            payload: payload,
            duration: 60
        )

        let toast = try XCTUnwrap(store.orderedToasts.first?.notification)
        XCTAssertEqual(toast.title, "Plugin")
        XCTAssertEqual(toast.payloadType, "custom.renderer")
        XCTAssertEqual(toast.payload, payload)
    }

    func testToastDedupeKeyReplacesVisibleToastFromSameSource() throws {
        let payload = try XCTUnwrap("{\"title\":\"Time to drink some water\"}".data(using: .utf8))

        surface.showToast(
            title: "Time to drink some water",
            body: nil,
            category: .system,
            sourceId: "water",
            payloadType: "water.reminder",
            payload: payload,
            duration: 60,
            dedupeKey: "active-reminder"
        )
        let firstId = try XCTUnwrap(store.orderedToasts.first?.notification.id)

        surface.showToast(
            title: "Time to drink some water",
            body: nil,
            category: .system,
            sourceId: "water",
            payloadType: "water.reminder",
            payload: payload,
            duration: 60,
            dedupeKey: "active-reminder"
        )

        XCTAssertEqual(store.orderedToasts.count, 1)
        XCTAssertNotEqual(store.orderedToasts.first?.notification.id, firstId)
    }

    func testDismissToastsForSessionReachesTheStore() {
        surface.showToast(
            title: "Session Toast",
            body: nil,
            category: .pluginNotification,
            sessionId: "session-dismiss",
            duration: 60
        )

        surface.dismissToastsForSession("session-dismiss")

        XCTAssertTrue(store.orderedToasts.isEmpty)
    }
}
