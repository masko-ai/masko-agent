import XCTest
@testable import masko

/// Every chip of every dial level takes the click, at every mascot size: a
/// click that falls through a chip closes the dial as an outside click.
final class QuickActionsDialHitTests: XCTestCase {
    private let mascotSides: [CGFloat] = [50, 100, 150, 200, 238, 300, 500, 720]
    /// The longest level: Back, five agents or mascots, More.
    private let longestLevel = 1 + AppMenuItem.mascotsPerPage + 1

    func testEveryPointOfEveryChipTakesTheClick() {
        let chipRadius = MascotOverlayGeometry.dialChipSize / 2
        for side in mascotSides {
            let host = MascotOverlayGeometry.hostSide(mascotSide: side)
            let size = CGSize(width: host, height: host)
            for count in 1...longestLevel {
                for index in 0..<count {
                    let center = MascotOverlayGeometry.dialChipCenter(index: index, count: count, hostSide: host)
                    // Every chip stays inside the host window.
                    XCTAssertTrue(center.x - chipRadius >= 0 && center.x + chipRadius <= host
                        && center.y - chipRadius >= 0 && center.y + chipRadius <= host,
                        "chip \(index)/\(count) leaves a \(host)pt host (mascot \(side))")
                    for dx in stride(from: -chipRadius, through: chipRadius, by: 4) {
                        for dy in stride(from: -chipRadius, through: chipRadius, by: 4)
                        where dx * dx + dy * dy <= chipRadius * chipRadius {
                            let point = CGPoint(x: center.x + dx, y: center.y + dy)
                            XCTAssertTrue(
                                MascotOverlayGeometry.dialTakesClick(at: point, hostSize: size),
                                "click at \(dx),\(dy) of chip \(index)/\(count) falls through (mascot \(side))"
                            )
                        }
                    }
                }
            }
        }
    }

    func testTheMascotMiddleStillReachesTheMascot() {
        for side in mascotSides {
            let host = MascotOverlayGeometry.hostSide(mascotSide: side)
            XCTAssertFalse(MascotOverlayGeometry.dialTakesClick(
                at: CGPoint(x: host / 2, y: host / 2), hostSize: CGSize(width: host, height: host)
            ))
        }
    }

    /// The square hole the dial used before cut the inner corner off chips on
    /// the diagonals: kept as the reason this test exists.
    func testTheOldSquareHoleLostDiagonalChips() {
        let side: CGFloat = 238
        let host = MascotOverlayGeometry.hostSide(mascotSide: side)
        let inset = MascotOverlayGeometry.ringGap + MascotOverlayGeometry.labelHeadroom
        let oldTakesClick = { (p: CGPoint) in
            !(p.x >= inset && p.x <= host - inset && p.y >= inset && p.y <= host - inset)
        }
        let lost = (0..<longestLevel).contains { index in
            let c = MascotOverlayGeometry.dialChipCenter(index: index, count: longestLevel, hostSide: host)
            let inner = CGPoint(x: c.x + (c.x < host / 2 ? 18 : -18), y: c.y + 18)
            return !oldTakesClick(inner)
        }
        XCTAssertTrue(lost)
    }
}
