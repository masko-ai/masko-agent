import AppKit
import XCTest
@testable import masko

@MainActor
final class AppStoreLifecycleCoordinatorTests: XCTestCase {

    func testForegroundReconcileIsThrottledAndRetriesHotkey() async throws {
        let workspaceCenter = NotificationCenter()
        var currentDate = Date(timeIntervalSince1970: 1_000)
        let coordinator = AppStoreLifecycleCoordinator(
            authNotificationCenter: NotificationCenter(),
            workspaceNotificationCenter: workspaceCenter,
            appNotificationCenter: NotificationCenter(),
            now: { currentDate }
        )
        var reconcileCount = 0
        var hotkeyStartCount = 0
        var hotkeyActive = false

        coordinator.installForegroundReconcileObserver(
            reconcileSessions: { reconcileCount += 1 },
            isHotkeyActive: { hotkeyActive },
            canStartHotkey: { true },
            startHotkey: { hotkeyStartCount += 1 }
        )

        workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        await drainMainActor()

        XCTAssertEqual(reconcileCount, 1)
        XCTAssertEqual(hotkeyStartCount, 1)

        currentDate = currentDate.addingTimeInterval(10)
        hotkeyActive = true
        workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        await drainMainActor()

        XCTAssertEqual(reconcileCount, 1)
        XCTAssertEqual(hotkeyStartCount, 1)

        currentDate = currentDate.addingTimeInterval(31)
        hotkeyActive = false
        workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        await drainMainActor()

        XCTAssertEqual(reconcileCount, 2)
        XCTAssertEqual(hotkeyStartCount, 2)
    }

    func testForegroundReconcileDoesNotRetryHotkeyWhenGateIsClosed() async throws {
        let workspaceCenter = NotificationCenter()
        let coordinator = AppStoreLifecycleCoordinator(
            authNotificationCenter: NotificationCenter(),
            workspaceNotificationCenter: workspaceCenter,
            appNotificationCenter: NotificationCenter(),
            now: { Date(timeIntervalSince1970: 1_000) }
        )
        var reconcileCount = 0
        var hotkeyStartCount = 0

        coordinator.installForegroundReconcileObserver(
            reconcileSessions: { reconcileCount += 1 },
            isHotkeyActive: { false },
            canStartHotkey: { false },
            startHotkey: { hotkeyStartCount += 1 }
        )

        workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        await drainMainActor()

        XCTAssertEqual(reconcileCount, 1)
        XCTAssertEqual(hotkeyStartCount, 0)
    }

    func testTerminationObserverRoutesStop() async throws {
        let appCenter = NotificationCenter()
        let coordinator = AppStoreLifecycleCoordinator(
            authNotificationCenter: NotificationCenter(),
            workspaceNotificationCenter: NotificationCenter(),
            appNotificationCenter: appCenter
        )
        var stopCount = 0

        coordinator.installTerminationObserver {
            stopCount += 1
        }

        appCenter.post(name: NSApplication.willTerminateNotification, object: nil)
        await drainMainActor()

        XCTAssertEqual(stopCount, 1)
    }

    func testStopRemovesObservers() async throws {
        let authCenter = NotificationCenter()
        let workspaceCenter = NotificationCenter()
        let appCenter = NotificationCenter()
        let coordinator = AppStoreLifecycleCoordinator(
            authNotificationCenter: authCenter,
            workspaceNotificationCenter: workspaceCenter,
            appNotificationCenter: appCenter
        )
        var callbackCount = 0

        coordinator.installForegroundReconcileObserver(
            reconcileSessions: { callbackCount += 1 },
            isHotkeyActive: { false },
            canStartHotkey: { true },
            startHotkey: { callbackCount += 1 }
        )
        coordinator.installTerminationObserver {
            callbackCount += 1
        }

        coordinator.stop()

        authCenter.post(name: .authDidSignIn, object: nil)
        authCenter.post(name: .authDidSignOut, object: nil)
        workspaceCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        appCenter.post(name: NSApplication.willTerminateNotification, object: nil)
        await drainMainActor()

        XCTAssertEqual(callbackCount, 0)
    }

    private func drainMainActor() async {
        await Task.yield()
        try? await Task.sleep(nanoseconds: 20_000_000)
        await Task.yield()
    }
}
