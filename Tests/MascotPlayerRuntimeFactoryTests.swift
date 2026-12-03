import XCTest
@testable import masko

/// The placement anchor the player factory resolves from the resting loop.
@MainActor
final class MascotPlayerRuntimeFactoryTests: XCTestCase {
    func testMasklessInitialLoopResolvesFullPanelPlacementOnce() {
        let config = MascotFixtures.idleOnly(name: "Runtime Mascot")
        var anchors: [MascotPanelHitTestRegion?] = []
        var document = MascotDeliveryDocument.wrapping(config)
        document.applyMacUpgrades()
        let prepared = MascotPlayableDelivery(
            config: config,
            document: document,
            source: nil,
            mascotKey: "config:\(config.name)"
        ).prepared()

        MascotPlayerRuntimeFactory.resolvePlacementAnchor(
            prepared: prepared,
            onPlacementAnchorResolved: { anchors.append($0) }
        )

        XCTAssertEqual(anchors.count, 1)
        XCTAssertNil(anchors[0], "a loop without a video makes the whole square the anchor")
        XCTAssertEqual(config.canonicalInitialLoopEdge?.id, "idle-loop")
    }
}
