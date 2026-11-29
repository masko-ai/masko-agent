import XCTest
@testable import masko

@MainActor
final class AppShellOverlayCompositionTests: XCTestCase {
    func testInstallWiresOverlayDependenciesAndAppStoreSurfaces() throws {
        let appStore = AppStore()
        let overlayManager = OverlayManager()
        defer { appStore.stop() }

        DesktopAppController.installOverlayComposition(
            appStore: appStore,
            overlayManager: overlayManager
        )

        let context = try XCTUnwrap(overlayManager.installedControlContext)
        XCTAssertTrue(context.hotkeyManager === appStore.hotkeyManager)
        XCTAssertTrue(context.sessionSwitcherStore === appStore.sessionSwitcherStore)
        XCTAssertTrue(context.interactionObserver === appStore.environmentMonitor.interaction)
        XCTAssertTrue(appStore.mascotOverlayRuntimeSurface === overlayManager.mascotOverlayRuntimeSurface)
        XCTAssertTrue(appStore.mascotOverlayPlacementSurface === overlayManager.mascotOverlayPlacementSurface)
        XCTAssertTrue(appStore.mascotOverlayRuntimeSurface is MascotOverlayRuntimeControlCoordinator)
        XCTAssertTrue(appStore.mascotOverlayPlacementSurface is MascotOverlayMovementCoordinator)
        XCTAssertTrue(appStore.overlayPresentationSurface === overlayManager.overlayPresentationSurface)
    }
}
