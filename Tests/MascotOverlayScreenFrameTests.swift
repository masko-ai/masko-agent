import AppKit
import XCTest
@testable import masko

/// Which display's visible frame a saved mascot origin resolves to.
@MainActor
final class MascotOverlayScreenFrameTests: XCTestCase {
    private typealias Screen = MascotOverlayStartupPolicy.ScreenFrame

    func testUsesTheDisplayContainingTheOrigin() {
        let screens = [
            Screen(
                frame: NSRect(x: 0, y: 0, width: 500, height: 500),
                visibleFrame: NSRect(x: 0, y: 24, width: 500, height: 476)
            ),
            Screen(
                frame: NSRect(x: 500, y: 0, width: 700, height: 600),
                visibleFrame: NSRect(x: 500, y: 40, width: 700, height: 540)
            ),
        ]

        XCTAssertEqual(
            MascotOverlayStartupPolicy.visibleFrame(
                containing: CGPoint(x: 600, y: 100),
                screens: screens,
                mainVisibleFrame: NSRect(x: 0, y: 0, width: 400, height: 400)
            ),
            NSRect(x: 500, y: 40, width: 700, height: 540)
        )
    }

    func testSupportsNegativeCoordinateDisplays() {
        let screens = [
            Screen(
                frame: NSRect(x: -800, y: 0, width: 800, height: 600),
                visibleFrame: NSRect(x: -800, y: 30, width: 800, height: 540)
            ),
            Screen(
                frame: NSRect(x: 0, y: 0, width: 800, height: 600),
                visibleFrame: NSRect(x: 0, y: 30, width: 800, height: 540)
            ),
        ]

        XCTAssertEqual(
            MascotOverlayStartupPolicy.visibleFrame(
                containing: CGPoint(x: -200, y: 100),
                screens: screens,
                mainVisibleFrame: NSRect(x: 0, y: 30, width: 800, height: 540)
            ),
            NSRect(x: -800, y: 30, width: 800, height: 540)
        )
    }

    func testAnOriginAtZeroIsARealPosition() {
        let screens = [
            Screen(
                frame: NSRect(x: 0, y: 0, width: 800, height: 600),
                visibleFrame: NSRect(x: 0, y: 30, width: 800, height: 540)
            ),
        ]
        let main = NSRect(x: 2000, y: 0, width: 400, height: 300)

        XCTAssertEqual(
            MascotOverlayStartupPolicy.visibleFrame(containing: .zero, screens: screens, mainVisibleFrame: main),
            NSRect(x: 0, y: 30, width: 800, height: 540)
        )
    }

    func testFallsBackToMainWithoutOriginOrMatchingDisplay() {
        let screens = [
            Screen(
                frame: NSRect(x: 1000, y: 1000, width: 200, height: 200),
                visibleFrame: NSRect(x: 1000, y: 1020, width: 200, height: 180)
            ),
        ]
        let main = NSRect(x: 20, y: 30, width: 400, height: 300)

        XCTAssertEqual(
            MascotOverlayStartupPolicy.visibleFrame(containing: nil, screens: screens, mainVisibleFrame: main),
            main
        )
        XCTAssertEqual(
            MascotOverlayStartupPolicy.visibleFrame(
                containing: CGPoint(x: 10, y: 10),
                screens: screens,
                mainVisibleFrame: main
            ),
            main
        )
    }

    func testFallsBackToZeroWithoutAnyDisplay() {
        XCTAssertEqual(
            MascotOverlayStartupPolicy.visibleFrame(containing: nil, screens: [], mainVisibleFrame: nil),
            .zero
        )
    }
}
