import XCTest
@testable import masko

@MainActor
final class MascotOverlayResizeStateTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "MascotOverlayResizeStateTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testInitializesFromPreferences() {
        defaults.set(220, forKey: "overlay_size")

        let state = MascotOverlayResizeState(
            preferences: MascotOverlayPreferences(defaults: defaults)
        )

        XCTAssertEqual(state.sizePixels, 220)
    }

    func testResizeModeStartsOffEvenWhenAnOldBuildSavedItOn() {
        defaults.set(true, forKey: "overlay_resize_mode")

        let state = MascotOverlayResizeState(
            preferences: MascotOverlayPreferences(defaults: defaults)
        )

        XCTAssertFalse(state.isResizeModeEnabled)
    }

    func testResizeModeStartsAndStopsWithoutBeingSaved() {
        let state = MascotOverlayResizeState(
            preferences: MascotOverlayPreferences(defaults: defaults)
        )

        state.startResizeMode()
        XCTAssertTrue(state.isResizeModeEnabled)
        XCTAssertNil(defaults.object(forKey: "overlay_resize_mode"))

        state.stopResizeMode()
        XCTAssertFalse(state.isResizeModeEnabled)
        XCTAssertNil(defaults.object(forKey: "overlay_resize_mode"))
    }

    func testLiveSizeUpdatesStateWithoutPersisting() {
        let state = MascotOverlayResizeState(
            preferences: MascotOverlayPreferences(defaults: defaults)
        )

        state.setLiveSize(275)

        XCTAssertEqual(state.sizePixels, 275)
        XCTAssertNil(defaults.object(forKey: "overlay_size"))
    }

    func testResizeDragGrowsByTheLargerOfRightAndDown() {
        let start = NSPoint(x: 100, y: 100)
        // Right 30, down 10: the larger delta wins.
        XCTAssertEqual(
            MascotResizeDrag.pixels(startSize: 150, startPoint: start, currentPoint: NSPoint(x: 130, y: 90)),
            180
        )
        // Screen Y grows upward, so moving down 40 grows the mascot.
        XCTAssertEqual(
            MascotResizeDrag.pixels(startSize: 150, startPoint: start, currentPoint: NSPoint(x: 100, y: 60)),
            190
        )
        // Up and left shrinks it.
        XCTAssertEqual(
            MascotResizeDrag.pixels(startSize: 150, startPoint: start, currentPoint: NSPoint(x: 80, y: 120)),
            130
        )
    }

    func testResizeDragClampsToTheCustomLimits() {
        let start = NSPoint(x: 0, y: 0)
        XCTAssertEqual(
            MascotResizeDrag.pixels(startSize: 150, startPoint: start, currentPoint: NSPoint(x: -500, y: 500)),
            OverlaySize.minimumCustomPixels
        )
        XCTAssertEqual(
            MascotResizeDrag.pixels(startSize: 150, startPoint: start, currentPoint: NSPoint(x: 5_000, y: 0)),
            OverlaySize.maximumCustomPixels
        )
    }

    func testPersistentSizeUpdatesStateAndDefaults() {
        let state = MascotOverlayResizeState(
            preferences: MascotOverlayPreferences(defaults: defaults)
        )

        state.setPersistentSize(260)

        XCTAssertEqual(state.sizePixels, 260)
        XCTAssertEqual(defaults.integer(forKey: "overlay_size"), 260)
    }
}
