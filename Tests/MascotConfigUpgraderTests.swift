import XCTest
@testable import masko

final class MascotConfigUpgraderTests: XCTestCase {
    override func tearDown() {
        UserDefaults.app.removeObject(forKey: "auth_user_id")
        try? FileManager.default.removeItem(
            at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json")
        )
        super.tearDown()
    }

    func testUpgradesLegacyClaudeTemplateBehaviorAndNodeInputsOnly() {
        let config = MaskoAnimationConfig(
            version: "1",
            name: "Legacy",
            initialNode: "idle",
            autoPlay: true,
            nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil)],
            edges: [
                MaskoAnimationEdge(
                    id: "edge",
                    source: "idle",
                    target: "idle",
                    isLoop: false,
                    duration: 0,
                    conditions: [
                        MaskoAnimationCondition(input: "claudeCode::isWorking", value: .bool(true)),
                        MaskoAnimationCondition(input: "claudeCode::hasPending", value: .bool(false)),
                        MaskoAnimationCondition(input: "claudeCode::isIdle", value: .bool(false)),
                        MaskoAnimationCondition(input: "claudeCode::PermissionRequest", value: .bool(true)),
                        MaskoAnimationCondition(input: "agent::isCompacting", value: .bool(false)),
                        MaskoAnimationCondition(input: "agent::isIdle", value: .bool(false)),
                        MaskoAnimationCondition(input: "nodeTime", op: ">=", value: .number(5000)),
                    ],
                    conditionGroups: [[
                        MaskoAnimationCondition(input: "mouseOver", value: .bool(true)),
                        MaskoAnimationCondition(input: "hitGround", value: .bool(true)),
                    ]],
                    videos: MaskoAnimationVideos(webm: nil, hevc: nil),
                    priority: nil,
                    speed: nil,
                    sound: nil,
                    movement: nil
                ),
            ],
            inputs: [
                MaskoAnimationInput(name: "clicked", type: "trigger", defaultValue: .bool(false), system: true),
            ],
            physics: nil
        )

        XCTAssertTrue(MascotConfigUpgrader.needsUpgrade(config))

        let upgraded = MascotConfigUpgrader.upgrade(config)
        XCTAssertEqual(upgraded.edges[0].conditions?[0].input, "behavior::working")
        XCTAssertEqual(upgraded.edges[0].conditions?[1].input, "behavior::attention")
        XCTAssertEqual(upgraded.edges[0].conditions?[2].input, "behavior::rest")
        XCTAssertEqual(upgraded.edges[0].conditions?[3].input, "claudeCode::PermissionRequest")
        XCTAssertEqual(upgraded.edges[0].conditions?[4].input, "behavior::waiting")
        XCTAssertEqual(upgraded.edges[0].conditions?[5].input, "behavior::rest")
        XCTAssertEqual(upgraded.edges[0].conditions?[6].input, "node::nodeTime")
        XCTAssertEqual(upgraded.edges[0].conditionGroups?[0][0].input, "mouseOver")
        XCTAssertEqual(upgraded.edges[0].conditionGroups?[0][1].input, "hitGround")
        XCTAssertEqual(upgraded.inputs?[0].name, "clicked")
        XCTAssertFalse(MascotConfigUpgrader.needsUpgrade(upgraded))
    }

    func testUpgradesLegacyInteractGraphToAttention() {
        let config = MaskoAnimationConfig(
            version: "2",
            name: "Legacy Interact",
            initialNode: "idle",
            autoPlay: true,
            nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil)],
            edges: [
                MaskoAnimationEdge(
                    id: "interact-edge",
                    source: "*",
                    target: "idle",
                    isLoop: false,
                    duration: 0,
                    conditions: [
                        MaskoAnimationCondition(input: "behavior::interact", value: .bool(true)),
                    ],
                    conditionGroups: [[
                        MaskoAnimationCondition(input: "behavior::interact", value: .bool(false)),
                    ]],
                    videos: MaskoAnimationVideos(webm: nil, hevc: nil),
                    priority: nil,
                    speed: nil,
                    sound: nil,
                    movement: nil
                ),
            ],
            inputs: [
                MaskoAnimationInput(
                    name: "behavior::interact",
                    type: "boolean",
                    defaultValue: .bool(false),
                    system: true
                ),
            ],
            physics: nil
        )

        XCTAssertTrue(MascotConfigUpgrader.needsUpgrade(config))
        let upgraded = MascotConfigUpgrader.upgrade(config)
        XCTAssertEqual(upgraded.edges[0].conditions?[0].input, "behavior::attention")
        XCTAssertEqual(upgraded.edges[0].conditionGroups?[0][0].input, "behavior::attention")
        XCTAssertEqual(upgraded.inputs?[0].name, "behavior::attention")
        XCTAssertFalse(MascotConfigUpgrader.needsUpgrade(upgraded))
    }

    func testMascotStoreUpgradesAndPersistsLegacyStoredMascotsOnLoad() throws {
        let legacyConfig = MaskoAnimationConfig(
            version: "1",
            name: "Stored Legacy",
            initialNode: "idle",
            autoPlay: true,
            nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil)],
            edges: [
                MaskoAnimationEdge(
                    id: "edge",
                    source: "idle",
                    target: "idle",
                    isLoop: false,
                    duration: 0,
                    conditions: [
                        MaskoAnimationCondition(input: "agent::isWorking", value: .bool(true)),
                        MaskoAnimationCondition(input: "nodeTime", op: ">=", value: .number(5000)),
                    ],
                    conditionGroups: nil,
                    videos: MaskoAnimationVideos(webm: nil, hevc: nil),
                    priority: nil,
                    speed: nil,
                    sound: nil,
                    movement: nil
                ),
            ],
            inputs: [
                MaskoAnimationInput(name: "clicked", type: "trigger", defaultValue: .bool(false), system: true),
            ],
            physics: nil
        )
        let stored = SavedMascot(
            id: UUID(),
            name: "Stored Legacy",
            config: legacyConfig,
            addedAt: Date(),
            templateSlug: nil,
            listingId: "listing-stored-legacy",
            mascotVersion: nil,
            marketplaceReleaseContentHash: nil,
            previewVideoUrl: nil
        )
        LocalStorage.save([stored], to: "mascots.json")

        let store = MascotStore()
        let loadedMascot = try XCTUnwrap(store.mascots.first)
        let loadedConfig = loadedMascot.config

        XCTAssertEqual(loadedConfig.edges[0].conditions?[0].input, "behavior::working")
        XCTAssertEqual(loadedConfig.edges[0].conditions?[1].input, "node::nodeTime")
        XCTAssertEqual(loadedConfig.inputs?[0].name, "clicked")

        let persisted = try XCTUnwrap(LocalStorage.load([SavedMascot].self, from: "mascots.json"))
        let persistedConfig = try XCTUnwrap(persisted.first?.config)
        XCTAssertEqual(persistedConfig.edges[0].conditions?[0].input, "behavior::working")
        XCTAssertEqual(persistedConfig.edges[0].conditions?[1].input, "node::nodeTime")
        XCTAssertEqual(persistedConfig.inputs?[0].name, "clicked")
    }

    func testLoadAddsNeutralMarketplaceIdentityWithoutChangingId() throws {
        let id = UUID()
        let mascot = SavedMascot(
            id: id,
            name: "Legacy Marketplace",
            config: MaskoAnimationConfig(
                version: "1",
                name: "Legacy Marketplace",
                initialNode: "idle",
                autoPlay: true,
                nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil)],
                edges: [],
                inputs: nil,
                physics: nil
            ),
            addedAt: Date(),
            templateSlug: "legacy-marketplace",
            listingId: "11111111-1111-4111-8111-111111111111",
            mascotVersion: 7,
            marketplaceReleaseContentHash: "sha256:legacy"
        )

        LocalStorage.save([mascot], to: "mascots.json")
        let upgraded = try XCTUnwrap(MascotStore().mascots.first)

        XCTAssertEqual(upgraded.id, id)
        XCTAssertEqual(upgraded.resourceKind, .marketplaceListing)
        XCTAssertEqual(upgraded.resourceId, mascot.listingId)
        XCTAssertEqual(upgraded.resourceVersionNumber, 7)
        XCTAssertEqual(upgraded.runtimeContentHash, "sha256:legacy")
    }
}
