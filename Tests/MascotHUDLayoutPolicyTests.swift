import XCTest
@testable import masko

final class MascotHUDLayoutPolicyTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)

    func testPermissionPrefersAboveStatsAndMinimumWidth() throws {
        let layout = try XCTUnwrap(MascotHUDLayoutPolicy.permissionLayout(
            mascotFrame: NSRect(x: 400, y: 200, width: 160, height: 160),
            statsFrame: NSRect(x: 380, y: 364, width: 200, height: 32),
            contentSize: CGSize(width: 200, height: 120),
            screenFrame: screen
        ))

        XCTAssertEqual(layout.rect, NSRect(x: 340, y: 400, width: 280, height: 120))
        XCTAssertEqual(layout.tailSide, .bottom)
        XCTAssertEqual(layout.tailPercent, 0.5, accuracy: 0.001)
    }

    func testPermissionUsesLeftSideNearRightScreenEdge() throws {
        let layout = try XCTUnwrap(MascotHUDLayoutPolicy.permissionLayout(
            mascotFrame: NSRect(x: 760, y: 600, width: 120, height: 120),
            statsFrame: NSRect(x: 720, y: 760, width: 200, height: 32),
            contentSize: CGSize(width: 280, height: 120),
            screenFrame: screen
        ))

        XCTAssertEqual(layout.rect, NSRect(x: 476, y: 668, width: 280, height: 120))
        XCTAssertEqual(layout.tailSide, .right)
        XCTAssertEqual(layout.tailPercent, 0.85, accuracy: 0.001)
    }

    func testPermissionUsesRightSideNearLeftScreenEdge() throws {
        let layout = try XCTUnwrap(MascotHUDLayoutPolicy.permissionLayout(
            mascotFrame: NSRect(x: 20, y: 600, width: 120, height: 120),
            statsFrame: NSRect(x: 0, y: 760, width: 200, height: 32),
            contentSize: CGSize(width: 280, height: 120),
            screenFrame: screen
        ))

        XCTAssertEqual(layout.rect, NSRect(x: 144, y: 668, width: 280, height: 120))
        XCTAssertEqual(layout.tailSide, .left)
        XCTAssertEqual(layout.tailPercent, 0.85, accuracy: 0.001)
    }

    func testPermissionFallsBackBelowWhenNoSideFits() throws {
        let layout = try XCTUnwrap(MascotHUDLayoutPolicy.permissionLayout(
            mascotFrame: NSRect(x: 100, y: 130, width: 100, height: 100),
            statsFrame: NSRect(x: 70, y: 248, width: 160, height: 32),
            contentSize: CGSize(width: 280, height: 120),
            screenFrame: NSRect(x: 0, y: 0, width: 300, height: 300)
        ))

        XCTAssertEqual(layout.rect, NSRect(x: 12, y: 6, width: 280, height: 120))
        XCTAssertEqual(layout.tailSide, .top)
        XCTAssertEqual(layout.tailPercent, 0.493, accuracy: 0.001)
    }

    func testPermissionIgnoresEmptyContent() {
        let layout = MascotHUDLayoutPolicy.permissionLayout(
            mascotFrame: NSRect(x: 400, y: 200, width: 160, height: 160),
            statsFrame: nil,
            contentSize: CGSize(width: 280, height: 10),
            screenFrame: screen
        )

        XCTAssertNil(layout)
    }
}
