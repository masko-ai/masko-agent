import AppKit
import XCTest
@testable import masko

@MainActor
final class MascotOverlayDisplayStateTests: XCTestCase {
    func testMeasuredStatsGeometryIsNormalizedAndPublishedOnce() {
        let displayState = MascotOverlayDisplayState()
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
        MascotOverlayDisplayState(visibleScreenFrames: { screenFrames })
    }
}
