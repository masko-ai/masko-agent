import AppKit
import XCTest
@testable import masko

final class MascotOverlayPanelLayoutPolicyTests: XCTestCase {
    func testStatsRectCentersAboveMascotUsingFixedWidthAndFittingHeight() {
        let rect = MascotOverlayPanelLayoutPolicy.statsRect(
            mascotRect: NSRect(x: 100, y: 120, width: 200, height: 200),
            fittingSize: CGSize(width: 260, height: 36)
        )

        XCTAssertEqual(rect, NSRect(x: 110, y: 324, width: 180, height: 36))
    }

    func testStatsRectUsesMinimumHeight() {
        let rect = MascotOverlayPanelLayoutPolicy.statsRect(
            mascotRect: NSRect(x: 100, y: 120, width: 200, height: 200),
            fittingSize: CGSize(width: 260, height: 8)
        )

        XCTAssertEqual(rect.height, 20)
    }

    func testInitialPermissionRectCentersAboveMascotAndStacksAboveStats() {
        let mascotRect = NSRect(x: 100, y: 120, width: 200, height: 200)
        let statsRect = NSRect(x: 110, y: 324, width: 180, height: 36)

        let rect = MascotOverlayPanelLayoutPolicy.initialPermissionRect(
            mascotRect: mascotRect,
            statsRect: statsRect
        )

        XCTAssertEqual(rect, NSRect(x: 60, y: 364, width: 280, height: 200))
    }
}
