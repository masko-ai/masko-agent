import AppKit
import XCTest
@testable import masko

final class MascotFacingPolicyTests: XCTestCase {
    func testRightFacingMascotMirrorsOnRightSideOfScreen() {
        let policy = MascotFacingPolicy()
        let screen = NSRect(x: 0, y: 0, width: 1_000, height: 800)

        XCTAssertFalse(
            policy.mirroredState(
                naturalFacing: .right,
                mascotFrame: NSRect(x: 100, y: 100, width: 100, height: 100),
                visibleScreenFrames: [screen],
                fallbackScreenFrame: nil,
                previousMirrored: false
            )
        )
        XCTAssertTrue(
            policy.mirroredState(
                naturalFacing: .right,
                mascotFrame: NSRect(x: 700, y: 100, width: 100, height: 100),
                visibleScreenFrames: [screen],
                fallbackScreenFrame: nil,
                previousMirrored: false
            )
        )
    }

    func testDisabledFaceScreenCenterNeverMirrors() {
        let policy = MascotFacingPolicy(isFaceScreenCenterEnabled: false)

        XCTAssertFalse(
            policy.mirroredState(
                naturalFacing: .right,
                mascotFrame: NSRect(x: 700, y: 100, width: 100, height: 100),
                visibleScreenFrames: [NSRect(x: 0, y: 0, width: 1_000, height: 800)],
                fallbackScreenFrame: nil,
                previousMirrored: true
            )
        )
    }

    func testMidpointDeadZonePreservesPreviousMirrorState() {
        let policy = MascotFacingPolicy()
        let screen = NSRect(x: 0, y: 0, width: 1_000, height: 800)

        XCTAssertTrue(
            policy.mirroredState(
                naturalFacing: .right,
                mascotFrame: NSRect(x: 449, y: 100, width: 100, height: 100),
                visibleScreenFrames: [screen],
                fallbackScreenFrame: nil,
                previousMirrored: true
            )
        )
        XCTAssertFalse(
            policy.mirroredState(
                naturalFacing: .right,
                mascotFrame: NSRect(x: 451, y: 100, width: 100, height: 100),
                visibleScreenFrames: [screen],
                fallbackScreenFrame: nil,
                previousMirrored: false
            )
        )
    }

    func testScreenSelectionPrefersScreenContainingMascotCenter() {
        let policy = MascotFacingPolicy()
        let screen = policy.visibleScreenFrame(
            containing: NSRect(x: 951, y: 100, width: 100, height: 100),
            in: [
                NSRect(x: 0, y: 0, width: 1_000, height: 800),
                NSRect(x: 1_000, y: 0, width: 1_000, height: 800),
            ]
        )

        XCTAssertEqual(screen, NSRect(x: 1_000, y: 0, width: 1_000, height: 800))
    }

    func testScreenSelectionFallsBackToLargestIntersection() {
        let policy = MascotFacingPolicy()
        let screen = policy.visibleScreenFrame(
            containing: NSRect(x: 390, y: 100, width: 300, height: 100),
            in: [
                NSRect(x: 0, y: 0, width: 400, height: 800),
                NSRect(x: 600, y: 0, width: 400, height: 800),
            ]
        )

        XCTAssertEqual(screen, NSRect(x: 600, y: 0, width: 400, height: 800))
    }
}
