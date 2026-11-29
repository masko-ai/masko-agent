import XCTest
import SwiftUI
@testable import masko

/// Tests for the notification UI system: toast lifecycle and
/// ``NotificationMessage`` persistence of payload fields.
@MainActor
final class NotificationUITests: XCTestCase {

    // MARK: - Helpers

    private func makeMessage(
        title: String = "T",
        category: NotificationCategory = .pluginNotification,
        payloadType: String = PayloadType.toast,
        payload: Data? = nil
    ) -> NotificationMessage {
        NotificationMessage(
            id: UUID(),
            kind: .toast,
            category: category,
            priority: .normal,
            source: .unknown,
            sourceId: "unknown",
            title: title,
            body: nil,
            createdAt: Date(),
            isRead: false,
            readAt: nil,
            resolution: .allowed,
            resolvedAt: nil,
            snoozedUntil: nil,
            archivedAt: nil,
            isActive: false,
            payloadType: payloadType,
            payload: payload
        )
    }

    // MARK: - NotificationMessage payload roundtrip

    func testMessagePreservesPayloadTypeAndPayload() {
        let payload = "{\"greeting\":\"hi\"}".data(using: .utf8)!
        let message = makeMessage(payloadType: "hello.world", payload: payload)
        XCTAssertEqual(message.payloadType, "hello.world")
        XCTAssertEqual(message.payload, payload)
    }

    func testMessageRoundtripsPayloadThroughCodable() throws {
        let payload = "{\"greeting\":\"hi\",\"emoji\":\"👋\"}".data(using: .utf8)!
        let original = makeMessage(payloadType: "hello.world", payload: payload)
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(NotificationMessage.self, from: encoded)
        XCTAssertEqual(decoded.payloadType, "hello.world")
        XCTAssertEqual(decoded.payload, payload)
    }

    func testMessageDecodesTypedPayload() throws {
        let payload = ToastPayload(pluginId: "test", title: "Hi", body: "world")
        let data = try JSONEncoder().encode(payload)
        let message = makeMessage(payloadType: PayloadType.toast, payload: data)

        let decoded = try XCTUnwrap(message.decode(ToastPayload.self))
        XCTAssertEqual(decoded.pluginId, "test")
        XCTAssertEqual(decoded.title, "Hi")
        XCTAssertEqual(decoded.body, "world")
    }

    // MARK: - NotificationStore toast lifecycle

    #if DEBUG
    func testShowToastAddsToHudItems() {
        let sandbox = TestSandbox()
        let store = NotificationStore(storageDirectory: sandbox.directory)
        defer { store.stopTimers(); sandbox.cleanup() }
        let surface = ControlSurfaceTestFactory.interactionSurface(for: store)

        let payload = "{\"greeting\":\"hi\"}".data(using: .utf8)!
        let baselineHud = surface.orderedToasts.count

        store.controlNotificationChannel.showToast(
            title: "Hello",
            body: "from a plugin",
            sourceId: "test.plugin",
            payloadType: "hello.world",
            payload: payload,
            duration: 60
        )

        XCTAssertEqual(surface.orderedToasts.count, baselineHud + 1)
        XCTAssertTrue(store.toasts.count >= 1)
        let toastState = store.toasts.values.first
        XCTAssertNotNil(toastState)
        XCTAssertEqual(toastState?.notification.payloadType, "hello.world")
        XCTAssertEqual(toastState?.notification.payload, payload)
    }

    func testDismissPluginToastRemovesFromHud() {
        let sandbox = TestSandbox()
        let store = NotificationStore(storageDirectory: sandbox.directory)
        defer { store.stopTimers(); sandbox.cleanup() }

        store.controlNotificationChannel.showToast(
            title: "X",
            body: nil,
            sourceId: "p",
            payloadType: "hello.world",
            payload: "{\"greeting\":\"hi\"}".data(using: .utf8)!,
            duration: 60
        )
        guard let id = store.toasts.keys.first else {
            return XCTFail("expected an active toast")
        }

        store.controlNotificationChannel.dismissToast(id: id)

        XCTAssertNil(store.toasts[id])
    }
    #endif
}
