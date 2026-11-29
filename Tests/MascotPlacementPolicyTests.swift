import XCTest
@testable import masko

final class MascotPlacementPolicyTests: XCTestCase {
    private let screen = NSRect(x: 100, y: 200, width: 1000, height: 800)
    private let panelSize = CGSize(width: 160, height: 120)

    func testTopLeftOriginUsesInsetFromVisibleFrame() {
        XCTAssertEqual(
            MascotPlacementPolicy.origin(for: .topLeft, panelSize: panelSize, screenFrame: screen),
            CGPoint(x: 140, y: 840)
        )
    }

    func testTopRightOriginUsesInsetAndPanelSize() {
        XCTAssertEqual(
            MascotPlacementPolicy.origin(for: .topRight, panelSize: panelSize, screenFrame: screen),
            CGPoint(x: 900, y: 840)
        )
    }

    func testBottomLeftOriginUsesInsetFromVisibleFrame() {
        XCTAssertEqual(
            MascotPlacementPolicy.origin(for: .bottomLeft, panelSize: panelSize, screenFrame: screen),
            CGPoint(x: 140, y: 240)
        )
    }

    func testBottomRightAndStayVisibleShareDefaultCorner() {
        let expected = CGPoint(x: 900, y: 240)

        XCTAssertEqual(
            MascotPlacementPolicy.origin(for: .bottomRight, panelSize: panelSize, screenFrame: screen),
            expected
        )
        XCTAssertEqual(
            MascotPlacementPolicy.origin(for: .stayVisible, panelSize: panelSize, screenFrame: screen),
            expected
        )
    }

    func testCenterOriginUsesScreenMidpoint() {
        XCTAssertEqual(
            MascotPlacementPolicy.origin(for: .center, panelSize: panelSize, screenFrame: screen),
            CGPoint(x: 520, y: 540)
        )
    }

    func testCustomInsetCanBeUsedForPolicyChecks() {
        XCTAssertEqual(
            MascotPlacementPolicy.origin(
                for: .bottomRight,
                panelSize: panelSize,
                screenFrame: screen,
                inset: 20
            ),
            CGPoint(x: 920, y: 220)
        )
    }
}
