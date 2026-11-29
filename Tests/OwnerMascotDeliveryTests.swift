import XCTest
@testable import masko

final class OwnerMascotDeliveryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        try? FileManager.default.removeItem(
            at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json")
        )
    }

    override func tearDown() {
        try? FileManager.default.removeItem(
            at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json")
        )
        super.tearDown()
    }

    func testOwnerMascotFixtureDecodesAndMatchesCoreCopy() throws {
        let desktopFixture = fixtureURL()
        let data = try Data(contentsOf: desktopFixture)
        let redemption = try JSONDecoder().decode(
            DesktopAuthorizationRedemption.self,
            from: data
        )

        XCTAssertEqual(redemption.authorization.resourceKind, .mascot)
        XCTAssertEqual(redemption.authorization.action, .install)
        XCTAssertEqual(redemption.delivery.kind, .mascot)
        XCTAssertEqual(
            redemption.delivery.mascotConfig?.runtimeBuildId,
            "b6650820-b4af-4191-a175-7bad48c60a58"
        )
        XCTAssertEqual(
            redemption.delivery.mascotConfig?.playableConfig?.edges.first?.videos.hevc,
            "https://signed.masko.ai/orbit.mov"
        )

        let coreFixture = desktopFixture
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("masko-core", isDirectory: true)
            .appendingPathComponent(
                "test-fixtures/desktop-bridge/v1/mascot-install-redemption.json"
            )
        if FileManager.default.fileExists(atPath: coreFixture.path) {
            XCTAssertEqual(
                try JSONSerialization.jsonObject(with: Data(contentsOf: coreFixture)) as? NSDictionary,
                try JSONSerialization.jsonObject(with: data) as? NSDictionary
            )
        }
    }

    func testOwnerMascotInstallAndUpdatePreserveLocalIdentity() throws {
        let data = try Data(contentsOf: fixtureURL())
        let redemption = try JSONDecoder().decode(
            DesktopAuthorizationRedemption.self,
            from: data
        )
        let response = try XCTUnwrap(redemption.delivery.mascotConfig)
        let store = MascotStore()

        let installed = try XCTUnwrap(
            store.installOwnerMascotAuthorization(response)
        )
        let initialId = installed.mascotId
        let saved = try XCTUnwrap(store.ownerMascot(resourceId: response.resourceId))
        XCTAssertEqual(saved.id, initialId)
        XCTAssertTrue(saved.isOwnerMascot)
        XCTAssertFalse(saved.isMarketplaceMascot)
        XCTAssertTrue(saved.isAllowedLibraryMascot)
        XCTAssertEqual(saved.sourceListingId, response.sourceListingId)

        let credentialOnlyRefresh = try XCTUnwrap(
            store.installOwnerMascotAuthorization(response)
        )
        XCTAssertEqual(credentialOnlyRefresh.mascotId, initialId)

        let updatedJSON = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: #""resource_version": "2""#, with: #""resource_version": "3""#)
            .replacingOccurrences(of: #""resource_version_number": 2"#, with: #""resource_version_number": 3"#)
            .replacingOccurrences(
                of: "b6650820-b4af-4191-a175-7bad48c60a58",
                with: "c7750820-b4af-4191-a175-7bad48c60a59"
            )
            .replacingOccurrences(
                of: "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                with: "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
            )
        let updatedRedemption = try JSONDecoder().decode(
            DesktopAuthorizationRedemption.self,
            from: Data(updatedJSON.utf8)
        )
        let updatedResponse = try XCTUnwrap(
            updatedRedemption.delivery.mascotConfig
        )
        let updated = try XCTUnwrap(
            store.installOwnerMascotAuthorization(updatedResponse)
        )

        XCTAssertEqual(updated.mascotId, initialId)
        XCTAssertEqual(store.mascots.count, 1)
        XCTAssertEqual(store.mascots.first?.resourceVersionNumber, 3)
        XCTAssertEqual(
            store.mascots.first?.runtimeBuildId,
            "c7750820-b4af-4191-a175-7bad48c60a59"
        )
    }

    func testOriginalOwnerMascotInstallDoesNotRequireSourceListing() throws {
        let fixture = String(
            decoding: try Data(contentsOf: fixtureURL()),
            as: UTF8.self
        )
        let originalMascotFixture = fixture.replacingOccurrences(
            of: #""source_listing_id": "11111111-1111-4111-8111-111111111111""#,
            with: #""source_listing_id": null"#
        )
        let redemption = try JSONDecoder().decode(
            DesktopAuthorizationRedemption.self,
            from: Data(originalMascotFixture.utf8)
        )
        let response = try XCTUnwrap(redemption.delivery.mascotConfig)
        XCTAssertNil(response.sourceListingId)

        let store = MascotStore()
        let installed = try XCTUnwrap(
            store.installOwnerMascotAuthorization(response)
        )
        let saved = try XCTUnwrap(
            store.mascots.first(where: { $0.id == installed.mascotId })
        )

        XCTAssertTrue(saved.isOwnerMascot)
        XCTAssertFalse(saved.isMarketplaceMascot)
        XCTAssertNil(saved.sourceListingId)
        XCTAssertNil(saved.listingId)
        XCTAssertNil(saved.templateSlug)
    }

    func testMarketplaceListingLookupFindsItsOwnerDeliveredMascot() throws {
        let redemption = try JSONDecoder().decode(
            DesktopAuthorizationRedemption.self,
            from: Data(contentsOf: fixtureURL())
        )
        let response = try XCTUnwrap(redemption.delivery.mascotConfig)
        let listingId = try XCTUnwrap(response.sourceListingId)
        let store = MascotStore()
        let installed = try XCTUnwrap(
            store.installOwnerMascotAuthorization(response)
        )

        let resolved = store.mascotInstalledFromListing(
            slug: "a-listing-slug-is-not-owner-identity",
            listingId: listingId
        )

        XCTAssertEqual(resolved?.id, installed.mascotId)
        XCTAssertEqual(store.mascots.count, 1)
        XCTAssertTrue(try XCTUnwrap(resolved).isOwnerMascot)
    }

    func testOwnerMascotInventoryUsesNeutralIdentity() throws {
        let redemption = try JSONDecoder().decode(
            DesktopAuthorizationRedemption.self,
            from: Data(contentsOf: fixtureURL())
        )
        let store = MascotStore()
        let installed = try XCTUnwrap(
            store.installOwnerMascotAuthorization(
                try XCTUnwrap(redemption.delivery.mascotConfig)
            )
        )

        let inventory = store.installedMascotInventory(
            activeMascotId: installed.mascotId
        )
        XCTAssertEqual(inventory.count, 1)
        XCTAssertEqual(inventory[0].resourceKind, .mascot)
        XCTAssertEqual(
            inventory[0].resourceId,
            "b4a10466-5a14-4a72-a4f9-37e7b61dce17"
        )
        XCTAssertTrue(inventory[0].isActive)
    }

    func testMarketplaceMascotIsAdoptedInPlaceWhenCustomized() throws {
        let ownerData = try Data(contentsOf: fixtureURL())
        let ownerRedemption = try JSONDecoder().decode(
            DesktopAuthorizationRedemption.self,
            from: ownerData
        )
        let ownerResponse = try XCTUnwrap(ownerRedemption.delivery.mascotConfig)
        let marketplaceV1 = try marketplaceResponse(
            version: 1,
            contentHash: "marketplace-hash-v1",
            behaviorName: "Idle"
        )
        let store = MascotStore()

        XCTAssertTrue(store.addOrReplaceFromMarketplace(marketplaceV1))
        let marketplaceLocalId = try XCTUnwrap(
            store.marketplaceMascot(
                slug: marketplaceV1.slug,
                listingId: marketplaceV1.listingId
            )?.id
        )
        XCTAssertEqual(
            store.marketplaceMascot(
                slug: marketplaceV1.slug,
                listingId: marketplaceV1.listingId
            )?.listingId,
            marketplaceV1.listingId
        )
        let ownerInstall = try XCTUnwrap(
            store.installOwnerMascotAuthorization(ownerResponse)
        )
        let ownerLocalId = ownerInstall.mascotId

        XCTAssertEqual(marketplaceLocalId, ownerLocalId)
        XCTAssertEqual(store.mascots.count, 1)
        XCTAssertNil(store.marketplaceMascot(
            slug: marketplaceV1.slug,
            listingId: marketplaceV1.listingId
        ))
        XCTAssertEqual(
            store.ownerMascot(resourceId: ownerResponse.resourceId)?.resourceKind,
            .mascot
        )
        XCTAssertEqual(
            store.ownerMascot(resourceId: ownerResponse.resourceId)?.isOwnerMascot,
            true
        )
        XCTAssertEqual(
            store.ownerMascot(resourceId: ownerResponse.resourceId)?.sourceListingId,
            marketplaceV1.listingId
        )

        let marketplaceV2 = try marketplaceResponse(
            version: 2,
            contentHash: "marketplace-hash-v2",
            behaviorName: "Running"
        )
        XCTAssertNil(store.applyMarketplaceUpdate(
            slug: marketplaceV1.slug,
            listingId: marketplaceV1.listingId,
            response: marketplaceV2
        ))
        XCTAssertTrue(store.addOrReplaceFromMarketplace(marketplaceV2))

        XCTAssertEqual(store.mascots.count, 1)
        XCTAssertEqual(
            store.ownerMascot(resourceId: ownerResponse.resourceId)?.id,
            marketplaceLocalId
        )
        XCTAssertEqual(
            store.ownerMascot(resourceId: ownerResponse.resourceId)?.id,
            ownerLocalId
        )
        XCTAssertEqual(
            store.ownerMascot(resourceId: ownerResponse.resourceId)?.resourceVersionNumber,
            ownerResponse.resourceVersionNumber
        )
        XCTAssertEqual(
            store.ownerMascot(resourceId: ownerResponse.resourceId)?.name,
            "Custom Orbit"
        )

        let ownerV3JSON = String(decoding: ownerData, as: UTF8.self)
            .replacingOccurrences(of: #""resource_version": "2""#, with: #""resource_version": "3""#)
            .replacingOccurrences(of: #""resource_version_number": 2"#, with: #""resource_version_number": 3"#)
            .replacingOccurrences(
                of: "b6650820-b4af-4191-a175-7bad48c60a58",
                with: "c7750820-b4af-4191-a175-7bad48c60a59"
            )
            .replacingOccurrences(
                of: "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                with: "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
            )
            .replacingOccurrences(of: "Custom Orbit", with: "Custom Orbit Updated")
        let ownerV3 = try XCTUnwrap(
            JSONDecoder()
                .decode(
                    DesktopAuthorizationRedemption.self,
                    from: Data(ownerV3JSON.utf8)
                )
                .delivery.mascotConfig
        )
        let ownerUpdate = try XCTUnwrap(
            store.installOwnerMascotAuthorization(ownerV3)
        )

        XCTAssertEqual(ownerUpdate.mascotId, ownerLocalId)
        XCTAssertEqual(
            store.ownerMascot(resourceId: ownerResponse.resourceId)?.resourceVersionNumber,
            3
        )
        XCTAssertEqual(
            store.ownerMascot(resourceId: ownerResponse.resourceId)?.name,
            "Custom Orbit Updated"
        )
        XCTAssertEqual(store.mascots.count, 1)
    }

    private func fixtureURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent(
                "Fixtures/DesktopBridge/v1/mascot-install-redemption.json"
            )
    }

    private func marketplaceResponse(
        version: Int,
        contentHash: String,
        behaviorName: String
    ) throws -> MarketplaceConfigResponse {
        try JSONDecoder().decode(
            MarketplaceConfigResponse.self,
            from: Data(
                """
                {
                  "slug": "custom-orbit-base",
                  "listing_id": "11111111-1111-4111-8111-111111111111",
                  "name": "Orbit Original",
                  "mascot_version": \(version),
                  "marketplace_release_content_hash": "\(contentHash)",
                  "marketplace_release_updated_at": "2026-08-03T00:00:00.000Z",
                  "config": {
                    "version": "1",
                    "name": "Orbit Original",
                    "initialNode": "behavior",
                    "autoPlay": true,
                    "nodes": [
                      { "id": "behavior", "name": "\(behaviorName)" }
                    ],
                    "edges": []
                  }
                }
                """.utf8
            )
        )
    }
}
