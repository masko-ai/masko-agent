import XCTest
@testable import masko

@MainActor
final class MascotToolAnimationsTests: XCTestCase {
    func testListsTheToolsAndServersTheCanvasAnimates() {
        func move(_ id: String, on input: String) -> MaskoAnimationEdge {
            MaskoAnimationEdge(
                id: id, source: "*", target: "idle", isLoop: false, duration: 1,
                conditions: [MaskoAnimationCondition(input: input, op: "==", value: .bool(true))],
                videos: MaskoAnimationVideos(webm: nil, hevc: nil)
            )
        }
        let config = MaskoAnimationConfig(
            version: "1", name: "Test", initialNode: "idle", autoPlay: true,
            nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil)],
            edges: [
                move("linear", on: "action::tool:linear"),
                move("issue", on: "action::tool:linear.create_issue"),
                move("bash", on: "action::tool:bash"),
                move("working", on: "behavior::working"),
                move("wave", on: "action::wave"),
            ]
        )

        XCTAssertEqual(MascotDirector.toolAnimations(in: config), ["bash", "linear", "linear.create_issue"])
        XCTAssertFalse(MascotDirector.animations(in: config).contains { $0.hasPrefix("tool:") },
                       "tool reactions are not animations an agent plays")
    }
}
