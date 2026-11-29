import XCTest
@testable import masko

final class MascotMarketplaceDeliveryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        try? FileManager.default.removeItem(
            at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json")
        )
    }

    override func tearDown() {
        UserDefaults.app.removeObject(forKey: "auth_user_id")
        try? FileManager.default.removeItem(
            at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json")
        )
        super.tearDown()
    }

    func testMarketplaceResponseUsesDeliveryRuntimeGraphAsPlayableConfig() throws {
        let response = try decodeResponse(
            """
            {
              "slug": "delivery-axolotl",
              "listing_id": "listing-1",
              "name": "Marketplace Name",
              "mascot_version": 3,
              "marketplace_release_content_hash": "hash-1",
              "marketplace_release_updated_at": "2026-05-09T00:00:00.000Z",
              "delivery": {
                "deliverySchemaVersion": 1,
                "target": "macos",
                "mode": "selected",
                "runtimeGraph": {
                  "runtimeGraphSchemaVersion": 1,
                  "target": "macos",
                  "version": "1",
                  "name": "Delivery Name",
                  "initialNode": "idle",
                  "autoPlay": true,
                  "nodes": [
                    {
                      "id": "idle",
                      "name": "Idle",
                      "transparentThumbnailUrl": "https://assets.masko.ai/thumb.png"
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
                        "hevc": "https://signed.masko.ai/idle.mov"
                      },
                      "priority": 10
                    }
                  ]
                },
                "release": {
                  "listingId": "listing-1",
                  "slug": "delivery-axolotl",
                  "mascotVersion": 3,
                  "contentHash": "hash-1",
                  "updatedAt": "2026-05-09T00:00:00.000Z"
                },
                "deliveryAccess": {
                  "urlMode": "signed",
                  "signedUrlExpiresAt": "2026-05-09T01:00:00.000Z",
                  "lastFetchedAt": "2026-05-09T00:00:00.000Z"
                }
              },
              "config": {
                "version": "1",
                "name": "Legacy Name",
                "initialNode": "legacy",
                "autoPlay": true,
                "nodes": [
                  { "id": "legacy", "name": "Legacy" }
                ],
                "edges": []
              }
            }
            """
        )

        let config = try XCTUnwrap(response.playableConfig)
        XCTAssertEqual(response.displayName, "Marketplace Name")
        XCTAssertEqual(config.name, "Delivery Name")
        XCTAssertEqual(config.initialNode, "idle")
        XCTAssertEqual(config.nodes.first?.transparentThumbnailUrl, "https://assets.masko.ai/thumb.png")
        XCTAssertEqual(config.edges.first?.videos.hevc, "https://signed.masko.ai/idle.mov")
        XCTAssertNil(config.edges.first?.videos.webm)
        XCTAssertEqual(response.delivery?.deliveryAccess?.urlMode, "signed")
    }

    func testMarketplaceResponseAcceptsConfigOnlyEnvelope() throws {
        let response = try decodeResponse(
            """
            {
              "slug": "legacy-axolotl",
              "listing_id": "listing-2",
              "mascot_version": 1,
              "marketplace_release_updated_at": "2026-05-09T00:00:00.000Z",
              "config": {
                "version": "1",
                "name": "Legacy Name",
                "initialNode": "idle",
                "autoPlay": true,
                "nodes": [
                  { "id": "idle", "name": "Idle" }
                ],
                "edges": []
              }
            }
            """
        )

        XCTAssertEqual(response.displayName, "Legacy Name")
        XCTAssertEqual(response.playableConfig?.name, "Legacy Name")
        XCTAssertNil(response.delivery)
    }

    func testMarketplaceResponseRequiresMascotVersionName() throws {
        let response = try decodeResponse(
            """
            {
              "slug": "new-name",
              "listing_id": "listing-new",
              "mascot_version": 4,
              "marketplace_release_updated_at": "2026-05-09T00:00:00.000Z",
              "config": {
                "version": "1",
                "name": "New Name",
                "initialNode": "idle",
                "autoPlay": true,
                "nodes": [
                  { "id": "idle", "name": "Idle" }
                ],
                "edges": []
              }
            }
            """
        )

        XCTAssertEqual(response.mascotVersion, 4)

        XCTAssertThrowsError(
            try decodeResponse(
                """
                {
                  "slug": "old-name",
                  "listing_id": "listing-old",
                  "snapshot_version": 4,
                  "marketplace_release_updated_at": "2026-05-09T00:00:00.000Z",
                  "config": {
                    "version": "1",
                    "name": "Old Name",
                    "initialNode": "idle",
                    "autoPlay": true,
                    "nodes": [
                      { "id": "idle", "name": "Idle" }
                    ],
                    "edges": []
                  }
                }
                """
            )
        )
    }

    func testMarketplaceResponseCanBeDeliveryOnly() throws {
        let response = try decodeResponse(
            """
            {
              "slug": "delivery-only",
              "listing_id": "listing-3",
              "mascot_version": 2,
              "marketplace_release_updated_at": "2026-05-09T00:00:00.000Z",
              "delivery": {
                "deliverySchemaVersion": 1,
                "target": "macos",
                "mode": "selected",
                "runtimeGraph": {
                  "runtimeGraphSchemaVersion": 1,
                  "target": "macos",
                  "version": "1",
                  "name": "Delivery Only",
                  "initialNode": "idle",
                  "autoPlay": true,
                  "nodes": [
                    { "id": "idle", "name": "Idle" }
                  ],
                  "edges": []
                }
              }
            }
            """
        )

        XCTAssertEqual(response.displayName, "Delivery Only")
        XCTAssertEqual(response.playableConfig?.initialNode, "idle")
    }

    func testDeliveryReadsFractionalPriorityAndSoundWithoutURL() throws {
        let response = try decodeResponse(
            """
            {
              "slug": "contract-one",
              "listing_id": "listing-c1",
              "mascot_version": 1,
              "marketplace_release_updated_at": "2026-10-25T00:00:00.000Z",
              "delivery": {
                "deliverySchemaVersion": 1,
                "target": "macos",
                "mode": "selected",
                "runtimeGraph": {
                  "runtimeGraphSchemaVersion": 1,
                  "target": "macos",
                  "version": "2.1",
                  "name": "Contract One",
                  "initialNode": "idle",
                  "autoPlay": true,
                  "nodes": [
                    { "id": "idle", "name": "Idle" },
                    { "id": "wave", "name": "Wave" }
                  ],
                  "edges": [
                    {
                      "id": "idle-loop",
                      "source": "idle",
                      "target": "idle",
                      "isLoop": true,
                      "duration": 1.5,
                      "videos": { "hevc": "https://signed.masko.ai/idle.mov" },
                      "priority": -0.5,
                      "sound": { "loop": true, "volume": 0.5 }
                    },
                    {
                      "id": "any-wave",
                      "source": "*",
                      "target": "wave",
                      "isLoop": false,
                      "duration": 0,
                      "videos": {},
                      "priority": 2.5,
                      "conditions": [{ "input": "action::wave" }],
                      "conditionGroups": [],
                      "sound": { "url": "https://signed.masko.ai/wave.mp3" }
                    }
                  ]
                }
              }
            }
            """
        )

        let config = try XCTUnwrap(response.playableConfig)
        XCTAssertEqual(config.edges.map(\.priority), [-0.5, 2.5])
        XCTAssertNil(config.edges[0].sound?.url, "a sound without url reads as no sound")
        XCTAssertEqual(config.edges[1].sound?.url, "https://signed.masko.ai/wave.mp3")
        XCTAssertEqual(config.edges[1].conditionGroups?.count, 0)
    }

    func testMarketplaceUpdatePreservesSavedMascotIdAndRefreshesMetadata() throws {
        let existing = SavedMascot(
            id: UUID(),
            name: "Old Strongman",
            config: config(name: "Old Strongman", initialNode: "idle"),
            addedAt: Date(),
            templateSlug: "marketplace-strongman",
            listingId: "listing-strongman",
            mascotVersion: 1,
            marketplaceReleaseContentHash: "hash-v1",
            previewVideoUrl: "https://assets.masko.ai/old-preview.mp4"
        )
        LocalStorage.save([existing], to: "mascots.json")
        let store = MascotStore()
        let response = try decodeResponse(
            """
            {
              "slug": "marketplace-strongman",
              "listing_id": "listing-strongman",
              "name": "Marketplace Strongman",
              "preview_video_url": "https://assets.masko.ai/new-preview.mp4",
              "mascot_version": 2,
              "marketplace_release_content_hash": "hash-v2",
              "marketplace_release_updated_at": "2026-05-20T17:22:16.436Z",
              "config": {
                "version": "2.0",
                "name": "Marketplace Strongman",
                "initialNode": "idle",
                "autoPlay": true,
                "nodes": [
                  { "id": "idle", "name": "Idle" },
                  { "id": "beat-step", "name": "Beat Step" }
                ],
                "edges": [
                  {
                    "id": "beat-step-loop",
                    "source": "beat-step",
                    "target": "beat-step",
                    "isLoop": true,
                    "duration": 2.0,
                    "videos": {
                      "hevc": "https://assets.masko.ai/beat-step.mov"
                    },
                    "priority": 35
                  }
                ]
              }
            }
            """
        )

        let update = store.applyMarketplaceUpdate(
            slug: "marketplace-strongman",
            listingId: "listing-strongman",
            response: response
        )

        XCTAssertEqual(update?.mascotId, existing.id)
        XCTAssertEqual(update?.previousVersion, 1)
        XCTAssertEqual(update?.mascotVersion, 2)
        XCTAssertEqual(update?.config.nodes.map(\.id), ["idle", "beat-step"])
        XCTAssertEqual(store.mascots.count, 1)
        XCTAssertEqual(store.mascots[0].id, existing.id)
        XCTAssertEqual(store.mascots[0].name, "Marketplace Strongman")
        XCTAssertEqual(store.mascots[0].mascotVersion, 2)
        XCTAssertEqual(store.mascots[0].marketplaceReleaseContentHash, "hash-v2")
        XCTAssertEqual(store.mascots[0].previewVideoUrl, "https://assets.masko.ai/new-preview.mp4")
    }

    func testMarketplaceUpdateCanReplaceRetiredListingInPlace() throws {
        let existing = SavedMascot(
            id: UUID(),
            name: "Old Strongman",
            config: config(name: "Old Strongman", initialNode: "idle"),
            addedAt: Date(),
            templateSlug: "api-marketplace-strongman-old",
            listingId: "old-listing",
            mascotVersion: 1,
            marketplaceReleaseContentHash: "hash-old",
            previewVideoUrl: nil
        )
        LocalStorage.save([existing], to: "mascots.json")
        let store = MascotStore()
        let response = try decodeResponse(
            """
            {
              "slug": "marketplace-strongman",
              "listing_id": "new-listing",
              "name": "Marketplace Strongman",
              "mascot_version": 1,
              "marketplace_release_content_hash": "hash-new",
              "marketplace_release_updated_at": "2026-05-20T17:22:16.436Z",
              "config": {
                "version": "2.0",
                "name": "Marketplace Strongman",
                "initialNode": "idle",
                "autoPlay": true,
                "nodes": [
                  { "id": "idle", "name": "Idle" },
                  { "id": "dumbbell-curls", "name": "Dumbbell Curls" }
                ],
                "edges": []
              }
            }
            """
        )

        let update = store.applyMarketplaceUpdate(
            slug: "api-marketplace-strongman-old",
            listingId: "old-listing",
            response: response
        )

        XCTAssertEqual(update?.mascotId, existing.id)
        XCTAssertEqual(store.mascots.count, 1)
        XCTAssertEqual(store.mascots[0].id, existing.id)
        XCTAssertEqual(store.mascots[0].templateSlug, "marketplace-strongman")
        XCTAssertEqual(store.mascots[0].listingId, "new-listing")
        XCTAssertEqual(store.mascots[0].marketplaceReleaseContentHash, "hash-new")
        XCTAssertEqual(store.mascots[0].config.nodes.map(\.id), ["idle", "dumbbell-curls"])
    }

    func testMarketplaceUpdateRepairsSameVersionMissingPresentationMetadata() throws {
        let existing = SavedMascot(
            id: UUID(),
            name: "Foxy",
            config: config(name: "Foxy", initialNode: "idle"),
            addedAt: Date(),
            templateSlug: "foxy",
            listingId: "listing-foxy",
            mascotVersion: 5,
            marketplaceReleaseContentHash: "hash-v5",
            previewVideoUrl: nil
        )
        LocalStorage.save([existing], to: "mascots.json")
        let store = MascotStore()
        let response = try decodeResponse(
            """
            {
              "slug": "foxy",
              "listing_id": "listing-foxy",
              "name": "Foxy",
              "mascot_version": 5,
              "marketplace_release_content_hash": "hash-v5",
              "marketplace_release_updated_at": "2026-06-30T00:00:00.000Z",
              "delivery": {
                "deliverySchemaVersion": 1,
                "target": "macos",
                "mode": "selected",
                "runtimeGraph": {
                  "runtimeGraphSchemaVersion": 1,
                  "target": "macos",
                  "version": "5",
                  "name": "Foxy",
                  "initialNode": "idle",
                  "autoPlay": true,
                  "presentation": {
                    "naturalFacing": "left"
                  },
                  "nodes": [
                    { "id": "idle", "name": "Idle" }
                  ],
                  "edges": []
                }
              }
            }
            """
        )

        XCTAssertTrue(
            MascotStore.shouldApplyMarketplaceUpdate(
                local: existing,
                localVersion: 5,
                fresh: response,
                shouldReplaceListing: false
            )
        )

        let update = store.applyMarketplaceUpdate(slug: "foxy", listingId: "listing-foxy", response: response)

        XCTAssertEqual(update?.config.presentation?.naturalFacing, .left)
        XCTAssertEqual(store.mascots[0].config.presentation?.naturalFacing, .left)
        XCTAssertEqual(store.mascots[0].mascotVersion, 5)
        XCTAssertEqual(store.mascots[0].marketplaceReleaseContentHash, "hash-v5")
    }

    func testSignedDeliveryCredentialsNeedRefreshBeforeTheyExpire() throws {
        let now = try XCTUnwrap(Self.iso8601Date("2026-07-14T12:00:00.000Z"))
        let expiringSoon = MascotDeliveryAccess(
            urlMode: "signed",
            signedUrlExpiresAt: "2026-07-14T12:30:00.000Z",
            lastFetchedAt: "2026-07-13T12:30:00.000Z"
        )
        let validForLonger = MascotDeliveryAccess(
            urlMode: "signed",
            signedUrlExpiresAt: "2026-07-14T14:00:00.000Z",
            lastFetchedAt: "2026-07-13T14:00:00.000Z"
        )
        let publicDelivery = MascotDeliveryAccess(
            urlMode: "public",
            signedUrlExpiresAt: nil,
            lastFetchedAt: "2026-07-14T12:00:00.000Z"
        )

        XCTAssertTrue(expiringSoon.needsCredentialRefresh(at: now, safetyWindow: 60 * 60))
        XCTAssertFalse(validForLonger.needsCredentialRefresh(at: now, safetyWindow: 60 * 60))
        XCTAssertFalse(publicDelivery.needsCredentialRefresh(at: now, safetyWindow: 60 * 60))
    }

    func testSameVersionDeliveryRefreshPersistsFreshSignedURLs() throws {
        let oldResponse = try deliveryResponse(
            videoURL: "https://signed.masko.ai/idle.mov?Expires=100",
            expiresAt: "2026-07-14T11:00:00.000Z",
            lastFetchedAt: "2026-07-13T11:00:00.000Z"
        )
        let existing = SavedMascot(
            id: UUID(),
            name: "Ko",
            config: try XCTUnwrap(oldResponse.playableConfig),
            addedAt: Date(),
            templateSlug: "ko",
            listingId: "listing-ko",
            mascotVersion: 9,
            marketplaceReleaseContentHash: "hash-v9",
            previewVideoUrl: nil,
            deliveryAccess: oldResponse.delivery?.deliveryAccess
        )
        LocalStorage.save([existing], to: "mascots.json")
        let store = MascotStore()
        let freshResponse = try deliveryResponse(
            videoURL: "https://signed.masko.ai/idle.mov?Expires=200",
            expiresAt: "2099-07-15T12:00:00.000Z",
            lastFetchedAt: "2099-07-14T12:00:00.000Z"
        )

        XCTAssertFalse(
            MascotStore.shouldApplyMarketplaceUpdate(
                local: existing,
                localVersion: 9,
                fresh: freshResponse,
                shouldReplaceListing: false
            )
        )

        let update = store.applyMarketplaceDeliveryRefresh(
            slug: "ko",
            listingId: "listing-ko",
            response: freshResponse
        )

        XCTAssertEqual(update?.mascotId, existing.id)
        XCTAssertEqual(update?.previousVersion, 9)
        XCTAssertEqual(update?.mascotVersion, 9)
        XCTAssertEqual(
            store.mascots[0].config.edges[0].videos.hevc,
            "https://signed.masko.ai/idle.mov?Expires=200"
        )
        XCTAssertEqual(store.mascots[0].deliveryAccess?.signedUrlExpiresAt, "2099-07-15T12:00:00.000Z")

        let reloadedStore = MascotStore()
        XCTAssertEqual(
            reloadedStore.mascots[0].config.edges[0].videos.hevc,
            "https://signed.masko.ai/idle.mov?Expires=200"
        )
        XCTAssertEqual(reloadedStore.mascots[0].mascotVersion, 9)
    }

    func testMarketplaceConfigErrorDecodesReplacementPayload() throws {
        let error = try JSONDecoder().decode(
            MascotStore.MarketplaceConfigErrorResponse.self,
            from: Data(
                """
                {
                  "error": "This listing has been replaced",
                  "code": "listing_replaced",
                  "owner_email": "owner@example.com",
                  "replacement_listing_id": "new-listing",
                  "replacement_slug": "marketplace-strongman",
                  "replacement_name": "Marketplace Strongman"
                }
                """.utf8
            )
        )

        XCTAssertEqual(error.code, "listing_replaced")
        XCTAssertEqual(error.ownerEmail, "owner@example.com")
        XCTAssertEqual(error.replacement.listingId, "new-listing")
        XCTAssertEqual(error.replacement.slug, "marketplace-strongman")
        XCTAssertEqual(error.replacement.name, "Marketplace Strongman")
    }

    private func decodeResponse(_ json: String) throws -> MarketplaceConfigResponse {
        try JSONDecoder().decode(MarketplaceConfigResponse.self, from: Data(json.utf8))
    }

    private func config(name: String, initialNode: String) -> MaskoAnimationConfig {
        MaskoAnimationConfig(
            version: "1",
            name: name,
            initialNode: initialNode,
            autoPlay: true,
            nodes: [MaskoAnimationNode(id: initialNode, name: initialNode.capitalized, transparentThumbnailUrl: nil)],
            edges: [],
            inputs: nil,
            physics: nil
        )
    }

    private func deliveryResponse(
        videoURL: String,
        expiresAt: String,
        lastFetchedAt: String
    ) throws -> MarketplaceConfigResponse {
        try decodeResponse(
            """
            {
              "slug": "ko",
              "listing_id": "listing-ko",
              "name": "Ko",
              "mascot_version": 9,
              "marketplace_release_content_hash": "hash-v9",
              "marketplace_release_updated_at": "2026-07-14T12:00:00.000Z",
              "delivery": {
                "deliverySchemaVersion": 1,
                "target": "macos",
                "mode": "selected",
                "runtimeGraph": {
                  "runtimeGraphSchemaVersion": 1,
                  "target": "macos",
                  "version": "9",
                  "name": "Ko",
                  "initialNode": "idle",
                  "autoPlay": true,
                  "nodes": [
                    { "id": "idle", "name": "Idle" }
                  ],
                  "edges": [
                    {
                      "id": "idle-loop",
                      "source": "idle",
                      "target": "idle",
                      "isLoop": true,
                      "duration": 1.5,
                      "videos": { "hevc": "\(videoURL)" },
                      "priority": 10
                    }
                  ]
                },
                "deliveryAccess": {
                  "urlMode": "signed",
                  "signedUrlExpiresAt": "\(expiresAt)",
                  "lastFetchedAt": "\(lastFetchedAt)"
                }
              }
            }
            """
        )
    }

    private static func iso8601Date(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value)
    }
}
