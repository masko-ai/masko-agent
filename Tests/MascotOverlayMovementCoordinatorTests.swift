import XCTest
@testable import masko

@MainActor
final class MascotOverlayMovementCoordinatorTests: XCTestCase {
    func testPhysicsPositionWritesPanelAndRepositionsHUDWithoutPersistingEveryFrame() {
        let panel = OverlayPanel(contentRect: NSRect(x: 10, y: 20, width: 120, height: 120))
        var saveCount = 0
        var hudCount = 0
        let coordinator = MascotOverlayMovementCoordinator(
            panel: { panel },
            runtime: { nil },
            currentSizePixels: { 120 },
            savePosition: { saveCount += 1 },
            scheduleHUDReposition: { hudCount += 1 }
        )

        coordinator.applyPhysicsPosition(CGPoint(x: 44, y: 55))

        XCTAssertEqual(panel.frame.origin, CGPoint(x: 44, y: 55))
        XCTAssertEqual(saveCount, 0)
        XCTAssertEqual(hudCount, 1)
    }

    func testPhysicsPositionSkipsNoOpFrameEffects() {
        let panel = OverlayPanel(contentRect: NSRect(x: 10, y: 20, width: 120, height: 120))
        var saveCount = 0
        var hudCount = 0
        let coordinator = MascotOverlayMovementCoordinator(
            panel: { panel },
            runtime: { nil },
            currentSizePixels: { 120 },
            savePosition: { saveCount += 1 },
            scheduleHUDReposition: { hudCount += 1 }
        )

        coordinator.applyPhysicsPosition(CGPoint(x: 10, y: 20))

        XCTAssertEqual(panel.frame.origin, CGPoint(x: 10, y: 20))
        XCTAssertEqual(saveCount, 0)
        XCTAssertEqual(hudCount, 0)
    }

    func testResizeSyncUpdatesPhysicsPosition() {
        let engine = PhysicsEngine()
        let coordinator = MascotOverlayMovementCoordinator(
            panel: { nil },
            runtime: { nil },
            currentSizePixels: { 120 },
            savePosition: {},
            scheduleHUDReposition: {}
        )
        coordinator.attachPhysicsEngine(engine)

        coordinator.syncAfterResize(side: 180, origin: CGPoint(x: 70, y: 80))

        XCTAssertEqual(engine.position, CGPoint(x: 70, y: 80))
    }

    func testAttachingPhysicsRefreshesBoundsAfterInstallingPanelScreenResolver() {
        let panel = OverlayPanel(contentRect: NSRect(x: 10, y: 20, width: 120, height: 120))
        let engine = PhysicsEngine()
        let coordinator = MascotOverlayMovementCoordinator(
            panel: { panel },
            runtime: { nil },
            currentSizePixels: { 120 },
            savePosition: {},
            scheduleHUDReposition: {}
        )

        coordinator.attachPhysicsEngine(engine)

        XCTAssertNotNil(engine.screenResolver)
        XCTAssertEqual(engine.screenBoundsRefreshCount, 1)
    }

    // MARK: - Placement

    func testPlaceMovesPhysicsToPolicyOriginThenSavesAndRepositions() throws {
        let panel = OverlayPanel(contentRect: NSRect(x: 10, y: 20, width: 160, height: 120))
        guard let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else {
            throw XCTSkip("No screen is available in this test environment")
        }
        let engine = PhysicsEngine()
        var events: [String] = []
        let coordinator = MascotOverlayMovementCoordinator(
            panel: { panel },
            runtime: { nil },
            currentSizePixels: { 160 },
            savePosition: { events.append("save") },
            scheduleHUDReposition: { events.append("hud") },
            notifyPlacementChanged: { events.append("placement") }
        )
        coordinator.attachPhysicsEngine(engine)

        coordinator.placeMascot(.topRight, animated: false)

        XCTAssertEqual(
            engine.position,
            MascotPlacementPolicy.origin(
                for: .topRight,
                panelSize: panel.frame.size,
                screenFrame: screen.visibleFrame
            )
        )
        XCTAssertEqual(events, ["save", "hud", "placement"])
    }

    func testPlaceNoOpsWithoutPhysics() {
        let panel = OverlayPanel(contentRect: NSRect(x: 10, y: 20, width: 160, height: 120))
        var events: [String] = []
        let coordinator = MascotOverlayMovementCoordinator(
            panel: { panel },
            runtime: { nil },
            currentSizePixels: { 160 },
            savePosition: { events.append("save") },
            scheduleHUDReposition: { events.append("hud") },
            notifyPlacementChanged: { events.append("placement") }
        )

        coordinator.placeMascot(.center, animated: true)

        XCTAssertEqual(events, [])
    }

    func testPlaceNoOpsWithoutPanel() {
        let engine = PhysicsEngine()
        var events: [String] = []
        let coordinator = MascotOverlayMovementCoordinator(
            panel: { nil },
            runtime: { nil },
            currentSizePixels: { 160 },
            savePosition: { events.append("save") },
            scheduleHUDReposition: { events.append("hud") },
            notifyPlacementChanged: { events.append("placement") }
        )
        coordinator.attachPhysicsEngine(engine)

        coordinator.placeMascot(.center, animated: true)

        XCTAssertEqual(events, [])
    }
}
