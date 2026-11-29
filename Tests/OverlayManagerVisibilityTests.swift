import AppKit
import XCTest
@testable import masko

final class MascotOverlayStartupPolicyTests: XCTestCase {
    @MainActor
    func testStartingMascotRectClampsSavedOffscreenOrigin() {
        let screen = NSRect(x: 0, y: 0, width: 1000, height: 700)

        let rect = MascotOverlayStartupPolicy.startingRect(
            savedX: 5000,
            savedY: 5000,
            hasSavedOrigin: true,
            sidePixels: 150,
            screenFrame: screen
        )

        XCTAssertEqual(rect.width, 150, accuracy: 0.001)
        XCTAssertEqual(rect.height, 150, accuracy: 0.001)
        XCTAssertEqual(rect.origin.x, 850, accuracy: 0.001)
        XCTAssertEqual(rect.origin.y, 550, accuracy: 0.001)
    }

    @MainActor
    func testStartingMascotRectUsesMinimumSizeWhenInputIsZero() {
        let screen = NSRect(x: 0, y: 0, width: 1000, height: 700)

        let rect = MascotOverlayStartupPolicy.startingRect(
            savedX: 0,
            savedY: 0,
            hasSavedOrigin: false,
            sidePixels: 0,
            screenFrame: screen
        )

        XCTAssertEqual(rect.width, 50, accuracy: 0.001)
        XCTAssertEqual(rect.height, 50, accuracy: 0.001)
        XCTAssertEqual(rect.origin.x, 910, accuracy: 0.001)
        XCTAssertEqual(rect.origin.y, 40, accuracy: 0.001)
    }

    @MainActor
    func testClampedMascotRectCapsSizeToScreenBounds() {
        let screen = NSRect(x: 100, y: 200, width: 120, height: 120)

        let rect = MascotOverlayStartupPolicy.clampedRect(
            origin: CGPoint(x: 140, y: 230),
            side: 400,
            screenFrame: screen
        )

        XCTAssertEqual(rect.width, 120, accuracy: 0.001)
        XCTAssertEqual(rect.height, 120, accuracy: 0.001)
        XCTAssertEqual(rect.origin.x, 100, accuracy: 0.001)
        XCTAssertEqual(rect.origin.y, 200, accuracy: 0.001)
    }
}

@MainActor
final class OverlayManagerSurfaceFrameTests: XCTestCase {
    func testRadialMenuUsesPhysicalHostFrameAndSuppressesOverlappingStats() throws {
        let mascotFrame = NSRect(x: 200, y: 200, width: 160, height: 160)
        let hostFrame = NSRect(x: 96, y: 96, width: 368, height: 368)
        let statsFrame = NSRect(x: 190, y: 365, width: 180, height: 28)
        let menuFrame = try XCTUnwrap(OverlayManager.mascotOverlayHostFrame(
            overlayHostFrame: hostFrame,
            mascotFrame: mascotFrame
        ))

        XCTAssertFalse(mascotFrame.intersects(statsFrame))
        XCTAssertTrue(menuFrame.intersects(statsFrame))

        let decisions = MaskoSurfaceArbiter.resolve([
            MaskoSurfaceParticipant(
                id: MascotOverlayDisplayState.statsSurfaceDefinition.id,
                frame: statsFrame,
                priority: 70,
                archetype: .hud,
                mode: .background
            ),
            MaskoSurfaceParticipant(
                id: AppMenuStore.surfaceDefinition.id,
                frame: menuFrame,
                priority: 90,
                archetype: .space,
                mode: .interrupt
            ),
        ])

        XCTAssertFalse(try XCTUnwrap(decisions.first {
            $0.participant.id == MascotOverlayDisplayState.statsSurfaceDefinition.id
        }).isVisible)
        XCTAssertTrue(try XCTUnwrap(decisions.first {
            $0.participant.id == AppMenuStore.surfaceDefinition.id
        }).isVisible)
    }
}

/// S3: Close in the mascot's right-click menu turns the mascot off the way
/// `OverlayManager` wires it (`closeMascot` runs `disableOverlay`), so the
/// menu bar and the next launch agree.
@MainActor
final class OverlayTurnOffPersistenceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "OverlayTurnOffPersistenceTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testTurningTheMascotOffKeepsItOffAfterARelaunch() {
        let preferences = MascotOverlayPreferences(defaults: defaults)
        preferences.isOverlayEnabled = true
        let host = CloseLifecycleHostSpy(isOverlayEnabled: true)
        let lifecycle = MascotOverlayModeLifecycleCoordinator(host: host, preferences: preferences)
        // The menu bar's Show mascot (and the hide shortcut) turn the
        // mascot off through the same lifecycle call.
        lifecycle.disableOverlay()

        XCTAssertFalse(host.isOverlayEnabled)
        XCTAssertFalse(preferences.isOverlayEnabled)
        XCTAssertTrue(host.events.contains("teardown"))

        // The next launch reads the same preferences and keeps it off.
        let relaunchedHost = CloseLifecycleHostSpy(isOverlayEnabled: false)
        let relaunched = MascotOverlayModeLifecycleCoordinator(
            host: relaunchedHost,
            preferences: MascotOverlayPreferences(defaults: defaults)
        )
        relaunched.restoreIfNeeded()

        XCTAssertFalse(MascotOverlayPreferences(defaults: defaults).isOverlayEnabled)
        XCTAssertEqual(relaunchedHost.events, [])
    }
}

@MainActor
private final class CloseLifecycleHostSpy: MascotOverlayModeLifecycleHost {
    var isOverlayEnabled: Bool
    var events: [String] = []

    init(isOverlayEnabled: Bool) {
        self.isOverlayEnabled = isOverlayEnabled
    }

    var isAnySessionWorkingForModeRestore: Bool { false }

    func setMascotOverlayEnabledForModeLifecycle(_ enabled: Bool) { isOverlayEnabled = enabled }
    func cancelSnoozeForModeLifecycle() {}
    func persistCurrentMascotOriginForModeSwitch() {}
    func teardownMascotForModeSwitch(clearConfig: Bool) { events.append("teardown") }
    func showConfigOverlayForModeLifecycle(_ config: MaskoAnimationConfig) { events.append("showConfig") }
    func updateAutoHideAfterModeRestore(isWorking: Bool) {}
    func restoreSnoozedOverlayForModeLifecycle(config: MaskoAnimationConfig?) -> Bool { false }
}
