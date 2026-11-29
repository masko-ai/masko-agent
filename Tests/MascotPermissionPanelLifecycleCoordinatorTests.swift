import AppKit
import XCTest
@testable import masko

@MainActor
final class MascotPermissionPanelLifecycleCoordinatorTests: XCTestCase {
    func testPendingChangeSchedulesRepositionOnlyForStandaloneBehavior() {
        let host = PermissionPanelLifecycleHostSpy()
        let surface = PermissionPanelLifecycleInputSurfaceSpy()
        let scheduler = PermissionPanelLifecycleSchedulerSpy()
        let coordinator = MascotPermissionPanelLifecycleCoordinator(
            host: host,
            inputCoordinator: MascotPermissionInputCoordinator(surface: surface),
            scheduleActiveRequestChange: scheduler.schedule
        )

        coordinator.replaceHandlers(onActiveRequestsChanged: .repositionOnly)
        surface.firePendingChanged()

        XCTAssertEqual(host.repositionCount, 0)
        XCTAssertEqual(host.dismissedActiveRequestIds, [])
        XCTAssertEqual(scheduler.pendingCount, 1)

        scheduler.runNext()

        XCTAssertEqual(host.repositionCount, 1)
        XCTAssertEqual(host.dismissedActiveRequestIds, [])
    }

    func testPendingChangeDismissesResolvedExpandedRequestWithActiveIdsForMascotBehavior() {
        let firstId = UUID()
        let secondId = UUID()
        let host = PermissionPanelLifecycleHostSpy()
        host.activeRequestIds = [firstId, secondId]
        let surface = PermissionPanelLifecycleInputSurfaceSpy()
        let scheduler = PermissionPanelLifecycleSchedulerSpy()
        let coordinator = MascotPermissionPanelLifecycleCoordinator(
            host: host,
            inputCoordinator: MascotPermissionInputCoordinator(surface: surface),
            scheduleActiveRequestChange: scheduler.schedule
        )

        coordinator.replaceHandlers(onActiveRequestsChanged: .repositionAndDismissResolvedExpandedRequest)
        surface.firePendingChanged()
        scheduler.runNext()

        XCTAssertEqual(host.repositionCount, 1)
        XCTAssertEqual(host.dismissedActiveRequestIds, [[firstId, secondId]])
    }

    func testTextInputFocusUsesActivePermissionPanel() {
        let host = PermissionPanelLifecycleHostSpy()
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
            styleMask: [.nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        host.permissionPanel = panel
        let surface = PermissionPanelLifecycleInputSurfaceSpy()
        let scheduler = PermissionPanelLifecycleSchedulerSpy()
        let coordinator = MascotPermissionPanelLifecycleCoordinator(
            host: host,
            inputCoordinator: MascotPermissionInputCoordinator(surface: surface),
            scheduleActiveRequestChange: scheduler.schedule
        )

        coordinator.replaceHandlers(onActiveRequestsChanged: .repositionOnly)
        surface.fireTextInputFocus()

        XCTAssertTrue(host.focusedPanels.first === panel)
    }

    func testTextInputFocusSkipsWhenNoPermissionPanelIsActive() {
        let host = PermissionPanelLifecycleHostSpy()
        let surface = PermissionPanelLifecycleInputSurfaceSpy()
        let scheduler = PermissionPanelLifecycleSchedulerSpy()
        let coordinator = MascotPermissionPanelLifecycleCoordinator(
            host: host,
            inputCoordinator: MascotPermissionInputCoordinator(surface: surface),
            scheduleActiveRequestChange: scheduler.schedule
        )

        coordinator.replaceHandlers(onActiveRequestsChanged: .repositionOnly)
        surface.fireTextInputFocus()

        XCTAssertEqual(host.focusedPanels.count, 0)
    }
}

@MainActor
private final class PermissionPanelLifecycleHostSpy: MascotPermissionPanelLifecycleHost {
    var permissionPanel: NSPanel?
    var activeRequestIds: Set<UUID> = []
    var focusedPanels: [NSPanel] = []
    var repositionCount = 0
    var dismissedActiveRequestIds: [Set<UUID>] = []

    var permissionPanelForLifecycle: NSPanel? {
        permissionPanel
    }

    var activeRequestIDsForLifecycle: Set<UUID> {
        activeRequestIds
    }

    func focusPermissionPanelForLifecycle(_ panel: NSPanel) {
        focusedPanels.append(panel)
    }

    func schedulePermissionPanelLifecycleReposition() {
        repositionCount += 1
    }

    func dismissResolvedExpandedRequestForLifecycle(activeRequestIds: Set<UUID>) {
        dismissedActiveRequestIds.append(activeRequestIds)
    }
}

@MainActor
private final class PermissionPanelLifecycleInputSurfaceSpy: MascotPermissionInputSurface {
    var pendingHandlers: [ControlInteractionLifecycleEvents.Token: () -> Void] = [:]
    var focusHandlers: [ControlInteractionLifecycleEvents.Token: () -> Void] = [:]

    func firePendingChanged() {
        pendingHandlers.values.forEach { $0() }
    }

    func fireTextInputFocus() {
        focusHandlers.values.forEach { $0() }
    }

    func onActiveRequestsChanged(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token {
        let token = UUID()
        pendingHandlers[token] = handler
        return token
    }

    func onRequestTextInputFocus(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token {
        let token = UUID()
        focusHandlers[token] = handler
        return token
    }

    func removeLifecycleHandler(_ token: ControlInteractionLifecycleEvents.Token) {
        pendingHandlers[token] = nil
        focusHandlers[token] = nil
    }
}

@MainActor
private final class PermissionPanelLifecycleSchedulerSpy {
    private var actions: [@MainActor () -> Void] = []

    var pendingCount: Int {
        actions.count
    }

    func schedule(_ action: @escaping @MainActor () -> Void) {
        actions.append(action)
    }

    func runNext() {
        let action = actions.removeFirst()
        action()
    }
}
