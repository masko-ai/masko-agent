import XCTest
@testable import masko

/// The placement anchor the player factory resolves from the resting loop.
@MainActor
final class MascotPlayerRuntimeFactoryTests: XCTestCase {
    func testMasklessInitialLoopResolvesFullPanelPlacementOnce() {
        let config = makeConfig()
        var anchors: [MascotPanelHitTestRegion?] = []

        MascotPlayerRuntimeFactory.resolvePlacementAnchor(
            config: config,
            onPlacementAnchorResolved: { anchors.append($0) }
        )

        XCTAssertEqual(anchors.count, 1)
        XCTAssertNil(anchors[0], "a loop without a video makes the whole square the anchor")
        XCTAssertEqual(config.canonicalInitialLoopEdge?.id, "idle-loop")
    }

    private func makeConfig() -> MaskoAnimationConfig {
        MaskoAnimationConfig(
            version: "1.0",
            name: "Runtime Mascot",
            initialNode: "idle",
            autoPlay: true,
            nodes: [
                MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil),
            ],
            edges: [
                MaskoAnimationEdge(
                    id: "idle-loop",
                    source: "idle",
                    target: "idle",
                    isLoop: true,
                    duration: 1.0,
                    conditions: nil,
                    conditionGroups: nil,
                    videos: MaskoAnimationVideos(webm: nil, hevc: nil),
                    priority: nil,
                    speed: nil,
                    sound: nil,
                    movement: nil
                ),
            ],
            inputs: nil,
            physics: nil
        )
    }
}
