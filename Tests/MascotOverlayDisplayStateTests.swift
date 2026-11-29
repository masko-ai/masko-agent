import AppKit
import XCTest
@testable import masko

@MainActor
final class MascotOverlayDisplayStateTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "MascotOverlayDisplayStateTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testInitializesFromPreferencesAndPersistsChanges() {
        let preferences = MascotOverlayPreferences(defaults: defaults)
        preferences.isDebugVisible = true
        preferences.isStatsVisible = false

        let displayState = MascotOverlayDisplayState(preferences: preferences)

        XCTAssertTrue(displayState.isDebugVisible)
        XCTAssertFalse(displayState.isStatsVisible)

        displayState.setDebugVisible(false)
        displayState.setStatsVisible(true)

        XCTAssertFalse(preferences.isDebugVisible)
        XCTAssertTrue(preferences.isStatsVisible)
    }

    func testMeasuredStatsGeometryIsNormalizedAndPublishedOnce() {
        let displayState = MascotOverlayDisplayState(
            preferences: MascotOverlayPreferences(defaults: defaults)
        )
        var geometryChanges = 0
        displayState.onStatsGeometryChanged = { geometryChanges += 1 }

        displayState.setStatsContentSize(CGSize(width: 600, height: 46))
        displayState.setStatsContentSize(CGSize(width: 120, height: 46.2))

        XCTAssertEqual(
            displayState.statsContentSize,
            CGSize(width: MascotOverlayGeometry.statsWidth, height: 46)
        )
        XCTAssertEqual(geometryChanges, 1)
    }

    func testFaceScreenCenterPreferenceDefaultsToTrueAndPersistsChanges() {
        let preferences = MascotOverlayPreferences(defaults: defaults)
        let displayState = MascotOverlayDisplayState(preferences: preferences)

        XCTAssertTrue(displayState.isFaceScreenCenterEnabled)

        displayState.setFaceScreenCenterEnabled(false)

        XCTAssertFalse(displayState.isFaceScreenCenterEnabled)
        XCTAssertFalse(preferences.isFaceScreenCenterEnabled)
    }

    func testDisablingFaceScreenCenterClearsMirrorState() {
        let displayState = makeFacingDisplayState()
        displayState.setPresentation(MascotPresentationConfig(naturalFacing: .right))
        displayState.updateMascotFacing(origin: CGPoint(x: 700, y: 100), side: 100)
        XCTAssertTrue(displayState.isFacingMirrored)

        displayState.setFaceScreenCenterEnabled(false)

        XCTAssertFalse(displayState.isFacingMirrored)
        displayState.updateMascotFacing(origin: CGPoint(x: 700, y: 100), side: 100)
        XCTAssertFalse(displayState.isFacingMirrored)
    }

    func testRightFacingMascotMirrorsOnlyOnRightSideOfScreen() {
        let displayState = makeFacingDisplayState()
        displayState.setPresentation(MascotPresentationConfig(naturalFacing: .right))

        displayState.updateMascotFacing(origin: CGPoint(x: 100, y: 100), side: 100)
        XCTAssertFalse(displayState.isFacingMirrored)

        displayState.updateMascotFacing(origin: CGPoint(x: 700, y: 100), side: 100)
        XCTAssertTrue(displayState.isFacingMirrored)
    }

    func testLeftFacingMascotMirrorsOnlyOnLeftSideOfScreen() {
        let displayState = makeFacingDisplayState()
        displayState.setPresentation(MascotPresentationConfig(naturalFacing: .left))

        displayState.updateMascotFacing(origin: CGPoint(x: 100, y: 100), side: 100)
        XCTAssertTrue(displayState.isFacingMirrored)

        displayState.updateMascotFacing(origin: CGPoint(x: 700, y: 100), side: 100)
        XCTAssertFalse(displayState.isFacingMirrored)
    }

    func testNeutralMascotNeverMirrorsFromScreenPosition() {
        let displayState = makeFacingDisplayState()
        displayState.setPresentation(MascotPresentationConfig(naturalFacing: .neutral))

        displayState.updateMascotFacing(origin: CGPoint(x: 700, y: 100), side: 100)
        XCTAssertFalse(displayState.isFacingMirrored)
    }

    func testRightFacingMascotKeepsMirrorStateInsideMidpointDeadZone() {
        let displayState = makeFacingDisplayState()
        displayState.setPresentation(MascotPresentationConfig(naturalFacing: .right))

        displayState.updateMascotFacing(origin: CGPoint(x: 700, y: 100), side: 100)
        XCTAssertTrue(displayState.isFacingMirrored)

        displayState.updateMascotFacing(origin: CGPoint(x: 449, y: 100), side: 100)
        XCTAssertTrue(displayState.isFacingMirrored)

        displayState.updateMascotFacing(origin: CGPoint(x: 300, y: 100), side: 100)
        XCTAssertFalse(displayState.isFacingMirrored)

        displayState.updateMascotFacing(origin: CGPoint(x: 451, y: 100), side: 100)
        XCTAssertFalse(displayState.isFacingMirrored)

        displayState.updateMascotFacing(origin: CGPoint(x: 700, y: 100), side: 100)
        XCTAssertTrue(displayState.isFacingMirrored)
    }

    func testScreenSelectionPrefersScreenContainingMascotCenter() {
        let displayState = makeFacingDisplayState(
            screenFrames: [
                NSRect(x: 0, y: 0, width: 1_000, height: 800),
                NSRect(x: 1_000, y: 0, width: 1_000, height: 800),
            ]
        )
        displayState.setPresentation(MascotPresentationConfig(naturalFacing: .right))

        displayState.updateMascotFacing(origin: CGPoint(x: 951, y: 100), side: 100)

        XCTAssertFalse(displayState.isFacingMirrored)
    }

    func testScreenSelectionFallsBackToLargestIntersectionWhenCenterIsInGap() {
        let displayState = makeFacingDisplayState(
            screenFrames: [
                NSRect(x: 0, y: 0, width: 400, height: 800),
                NSRect(x: 600, y: 0, width: 400, height: 800),
            ]
        )
        displayState.setPresentation(MascotPresentationConfig(naturalFacing: .right))

        displayState.updateMascotFacing(origin: CGPoint(x: 390, y: 100), side: 300)

        XCTAssertFalse(displayState.isFacingMirrored)
    }

    func testScreenSelectionFallsBackToFirstFrameWhenMascotDoesNotIntersectScreens() {
        let displayState = makeFacingDisplayState(
            screenFrames: [
                NSRect(x: 1_000, y: 0, width: 1_000, height: 800),
                NSRect(x: 3_000, y: 0, width: 1_000, height: 800),
            ]
        )
        displayState.setPresentation(MascotPresentationConfig(naturalFacing: .right))

        displayState.updateMascotFacing(origin: CGPoint(x: 2_500, y: 100), side: 100)

        XCTAssertTrue(displayState.isFacingMirrored)
    }

    private func makeFacingDisplayState(
        screenFrames: [NSRect] = [NSRect(x: 0, y: 0, width: 1_000, height: 800)]
    ) -> MascotOverlayDisplayState {
        MascotOverlayDisplayState(
            preferences: MascotOverlayPreferences(defaults: defaults),
            visibleScreenFrames: {
                screenFrames
            }
        )
    }
}
