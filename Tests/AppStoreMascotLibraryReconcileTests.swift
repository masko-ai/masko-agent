import XCTest
@testable import masko

@MainActor
final class AppStoreMascotLibraryReconcileTests: XCTestCase {
    override func setUp() {
        super.setUp()
        cleanup()
    }

    override func tearDown() {
        cleanup()
        super.tearDown()
    }

    func testChoosesOwnedKoWhenActiveMascotWasPruned() async throws {
        let appStore = AppStore()
        let overlayManager = OverlayManager()
        let other = try marketplaceResponse(slug: "mittens", listingId: "listing-mittens", name: "Mittens")
        let ko = try marketplaceResponse(
            slug: "ko",
            listingId: "444f32f6-0a1a-47d4-bd56-34573eaf6514",
            name: "Ko (幸)"
        )
        XCTAssertTrue(appStore.mascotStore.addOrReplaceFromMarketplace(other))
        XCTAssertTrue(appStore.mascotStore.addOrReplaceFromMarketplace(ko))
        appStore.setActiveMascotId(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))

        let reconciled = appStore.reconcileActiveMascotAfterLibrarySync(
            overlayManager: overlayManager,
            activateIfNeeded: false
        )

        let mascot = try XCTUnwrap(reconciled)
        XCTAssertEqual(mascot.templateSlug, "ko")
        XCTAssertEqual(appStore.activeMascotId, mascot.id)
    }

    func testKeepsExistingOwnedActiveMascot() async throws {
        let appStore = AppStore()
        let overlayManager = OverlayManager()
        let other = try marketplaceResponse(slug: "mittens", listingId: "listing-mittens", name: "Mittens")
        XCTAssertTrue(appStore.mascotStore.addOrReplaceFromMarketplace(other))
        let mascot = try XCTUnwrap(appStore.mascotStore.mascots.first)
        appStore.setActiveMascotId(mascot.id)

        let reconciled = appStore.reconcileActiveMascotAfterLibrarySync(
            overlayManager: overlayManager,
            activateIfNeeded: false
        )

        XCTAssertEqual(reconciled?.id, mascot.id)
        XCTAssertEqual(appStore.activeMascotId, mascot.id)
    }

    func testClearsMissingActiveMascotWhenOwnedLibraryIsEmpty() {
        let appStore = AppStore()
        let overlayManager = OverlayManager()
        appStore.setActiveMascotId(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))

        let reconciled = appStore.reconcileActiveMascotAfterLibrarySync(
            overlayManager: overlayManager,
            activateIfNeeded: false
        )

        XCTAssertNil(reconciled)
        XCTAssertNil(appStore.activeMascotId)
        XCTAssertTrue(appStore.mascotStore.mascots.isEmpty)
    }

    func testClearsPersistedRestoreConfigWhenOwnedLibraryIsEmpty() throws {
        let appStore = AppStore()
        let overlayManager = OverlayManager()
        MascotOverlayPreferences().overlayConfigData = try encodedConfig(name: "Legacy Local")

        let reconciled = appStore.reconcileActiveMascotAfterLibrarySync(
            overlayManager: overlayManager,
            activateIfNeeded: false
        )

        XCTAssertNil(reconciled)
        XCTAssertNil(MascotOverlayPreferences().overlayConfigData)
    }

    func testReplacesStaleRestoreConfigWithAllowedActiveMascot() throws {
        let appStore = AppStore()
        let overlayManager = OverlayManager()
        let ko = try marketplaceResponse(
            slug: "ko",
            listingId: "444f32f6-0a1a-47d4-bd56-34573eaf6514",
            name: "Ko (幸)"
        )
        XCTAssertTrue(appStore.mascotStore.addOrReplaceFromMarketplace(ko))
        let mascot = try XCTUnwrap(appStore.mascotStore.mascots.first)
        appStore.setActiveMascotId(mascot.id)
        MascotOverlayPreferences().overlayConfigData = try encodedConfig(name: "Legacy Local")

        let reconciled = appStore.reconcileActiveMascotAfterLibrarySync(
            overlayManager: overlayManager,
            activateIfNeeded: false
        )

        XCTAssertEqual(reconciled?.id, mascot.id)
        let data = try XCTUnwrap(MascotOverlayPreferences().overlayConfigData)
        let decoded = try JSONDecoder().decode(MaskoAnimationConfig.self, from: data)
        XCTAssertEqual(decoded.name, "Ko (幸)")
    }

    func testUseBeforeStartupResolvesOnlyPicksTheMascot() throws {
        let appStore = AppStore()
        let overlayManager = OverlayManager()
        let ko = try marketplaceResponse(
            slug: "ko",
            listingId: "444f32f6-0a1a-47d4-bd56-34573eaf6514",
            name: "Ko (幸)"
        )
        XCTAssertTrue(appStore.mascotStore.addOrReplaceFromMarketplace(ko))
        let mascot = try XCTUnwrap(appStore.mascotStore.mascots.first)

        // No overlay runtime is installed yet: showing would crash.
        appStore.useMascot(mascot.id, overlayManager: overlayManager, reason: "window_mascot")

        XCTAssertEqual(appStore.activeMascotId, mascot.id)
        XCTAssertEqual(appStore.mascotPickedDuringStartup, mascot.id)
        XCTAssertFalse(overlayManager.isOverlayActive)
        let data = try XCTUnwrap(MascotOverlayPreferences().overlayConfigData)
        let decoded = try JSONDecoder().decode(MaskoAnimationConfig.self, from: data)
        XCTAssertEqual(decoded.name, "Ko (幸)")
    }

    private func cleanup() {
        UserDefaults.app.removeObject(forKey: "auth_user_id")
        UserDefaults.app.removeObject(forKey: "activeMascotId")
        MascotOverlayPreferences().clearOverlayRestoreState()
        try? FileManager.default.removeItem(
            at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json")
        )
    }

    private func encodedConfig(name: String) throws -> Data {
        try JSONEncoder().encode(
            MaskoAnimationConfig(
                version: "1.0",
                name: name,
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
        )
    }

    private func marketplaceResponse(
        slug: String,
        listingId: String,
        name: String
    ) throws -> MarketplaceConfigResponse {
        try JSONDecoder().decode(
            MarketplaceConfigResponse.self,
            from: Data(
                """
                {
                  "slug": "\(slug)",
                  "listing_id": "\(listingId)",
                  "name": "\(name)",
                  "mascot_version": 1,
                  "marketplace_release_content_hash": "hash-\(slug)",
                  "marketplace_release_updated_at": "2026-06-09T00:00:00.000Z",
                  "delivery": {
                    "deliverySchemaVersion": 1,
                    "target": "macos",
                    "mode": "selected",
                    "runtimeGraph": {
                      "runtimeGraphSchemaVersion": 1,
                      "target": "macos",
                      "version": "1",
                      "name": "\(name)",
                      "initialNode": "idle",
                      "autoPlay": true,
                      "nodes": [
                        {
                          "id": "idle",
                          "name": "Idle",
                          "transparentThumbnailUrl": "https://assets.masko.ai/\(slug).png"
                        }
                      ],
                      "edges": [
                        {
                          "id": "idle-loop",
                          "source": "idle",
                          "target": "idle",
                          "isLoop": true,
                          "duration": 1.5,
                          "videos": {
                            "hevc": "https://assets.masko.ai/\(slug)-idle.mov"
                          },
                          "priority": 10
                        }
                      ]
                    }
                  }
                }
                """.utf8
            )
        )
    }
}
