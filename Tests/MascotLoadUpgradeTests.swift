import XCTest
@testable import masko

final class MascotLoadUpgradeTests: XCTestCase {
    override func tearDown() {
        UserDefaults.app.removeObject(forKey: "auth_user_id")
        try? FileManager.default.removeItem(
            at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json")
        )
        super.tearDown()
    }

    func testOldClaudeTemplateUpgradesOnLoad() throws {
        let stored = SavedMascot(
            id: UUID(),
            name: "Old Claude Template",
            config: oldClaudeTemplateConfig(),
            addedAt: Date(),
            templateSlug: "old-claude-template",
            listingId: "listing-old-claude-template"
        )
        LocalStorage.save([stored], to: "mascots.json")
        let store = MascotStore()
        let mascot = try XCTUnwrap(store.mascots.first)

        XCTAssertEqual(mascot.config.edges[0].conditions?[0].input, "behavior::working")
        XCTAssertEqual(mascot.config.edges[0].conditions?[1].input, "behavior::attention")
        XCTAssertEqual(mascot.config.edges[0].conditions?[2].input, "node::nodeTime")

        let persisted = try XCTUnwrap(LocalStorage.load([SavedMascot].self, from: "mascots.json"))
        let persistedConfig = try XCTUnwrap(persisted.first(where: { $0.id == mascot.id })?.config)
        XCTAssertEqual(persistedConfig.edges[0].conditions?[0].input, "behavior::working")
    }

    private func oldClaudeTemplateConfig() -> MaskoAnimationConfig {
        MaskoAnimationConfig(
            version: "1",
            name: "Old Claude Template",
            initialNode: "idle",
            autoPlay: true,
            nodes: [
                MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil),
                MaskoAnimationNode(id: "working", name: "Working", transparentThumbnailUrl: nil),
            ],
            edges: [
                MaskoAnimationEdge(
                    id: "edge",
                    source: "idle",
                    target: "working",
                    isLoop: false,
                    duration: 0,
                    conditions: [
                        MaskoAnimationCondition(input: "claudeCode::isWorking", value: .bool(true)),
                        MaskoAnimationCondition(input: "claudeCode::hasPending", value: .bool(false)),
                        MaskoAnimationCondition(input: "nodeTime", op: ">=", value: .number(500)),
                    ],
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
