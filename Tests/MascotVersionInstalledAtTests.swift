import XCTest
@testable import masko

/// When this Mac last installed a new version of a saved mascot. Change
/// mascot lists the most recent first.
final class MascotVersionInstalledAtTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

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

    // MARK: Recording

    func testOwnerUpdateRecordsTheVersionTimeAndACredentialRefreshDoesNot() throws {
        var clock = start
        let store = MascotStore(now: { clock })
        let v4 = MascotFixtures.ownerConfigResponse(resourceId: "m-big-cat", name: "Big cat", version: 4)

        store.installOwnerMascotAuthorization(v4)
        var saved = try XCTUnwrap(store.ownerMascot(resourceId: "m-big-cat"))
        XCTAssertEqual(saved.addedAt, start)
        XCTAssertEqual(saved.versionInstalledAt, start)

        // Same release again: only the delivery credentials change.
        clock = start.addingTimeInterval(600)
        store.installOwnerMascotAuthorization(v4)
        saved = try XCTUnwrap(store.ownerMascot(resourceId: "m-big-cat"))
        XCTAssertEqual(saved.versionInstalledAt, start)

        let updatedAt = start.addingTimeInterval(1_200)
        clock = updatedAt
        store.installOwnerMascotAuthorization(
            MascotFixtures.ownerConfigResponse(resourceId: "m-big-cat", name: "Big cat", version: 5)
        )
        saved = try XCTUnwrap(store.ownerMascot(resourceId: "m-big-cat"))
        XCTAssertEqual(saved.addedAt, start)
        XCTAssertEqual(saved.versionInstalledAt, updatedAt)
        XCTAssertEqual(saved.resourceVersionNumber, 5)

        // Written to mascots.json.
        let reloaded = MascotStore()
        XCTAssertEqual(reloaded.ownerMascot(resourceId: "m-big-cat")?.versionInstalledAt, updatedAt)
    }

    func testMarketplaceUpdateRecordsTheVersionTimeAndASameReleaseRepairDoesNot() throws {
        var clock = start
        let store = MascotStore(now: { clock })
        XCTAssertTrue(store.addOrReplaceFromMarketplace(try marketplaceResponse(version: 1, hash: "hash-v1")))
        XCTAssertEqual(store.mascots.first?.addedAt, start)
        XCTAssertEqual(store.mascots.first?.versionInstalledAt, start)

        // Same version and hash: a presentation repair, not a new version.
        clock = start.addingTimeInterval(600)
        XCTAssertNotNil(store.applyMarketplaceUpdate(
            slug: "foxy",
            listingId: "listing-foxy",
            response: try marketplaceResponse(version: 1, hash: "hash-v1", naturalFacing: "left")
        ))
        XCTAssertEqual(store.mascots.first?.versionInstalledAt, start)

        let updatedAt = start.addingTimeInterval(1_200)
        clock = updatedAt
        XCTAssertNotNil(store.applyMarketplaceUpdate(
            slug: "foxy",
            listingId: "listing-foxy",
            response: try marketplaceResponse(version: 2, hash: "hash-v2")
        ))
        XCTAssertEqual(store.mascots.first?.addedAt, start)
        XCTAssertEqual(store.mascots.first?.versionInstalledAt, updatedAt)
    }

    func testOldSavedMascotWithoutTheFieldDecodes() throws {
        let json = """
        [{
          "savedMascotSchemaVersion": 2,
          "id": "6B1E3F0A-1C2D-4E5F-8A9B-0C1D2E3F4A5B",
          "name": "Big cat",
          "addedAt": 780000000,
          "resourceKind": "mascot",
          "resourceId": "m-big-cat",
          "resourceVersionNumber": 3,
          "runtimeBuildId": "build-3",
          "runtimeContentHash": "hash-3",
          "config": {
            "version": "1",
            "name": "Big cat",
            "initialNode": "idle",
            "autoPlay": true,
            "nodes": [{ "id": "idle", "name": "Idle" }],
            "edges": []
          }
        }]
        """
        let decoded = try JSONDecoder().decode([SavedMascot].self, from: Data(json.utf8))
        let mascot = try XCTUnwrap(decoded.first)
        XCTAssertEqual(mascot.addedAt, Date(timeIntervalSinceReferenceDate: 780_000_000))
        XCTAssertNil(mascot.versionInstalledAt)

        // Nil stays out of the file; a time round-trips.
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(mascot)) as? [String: Any]
        XCTAssertNil(encoded?["versionInstalledAt"])
        var stamped = mascot
        stamped.versionInstalledAt = start
        let roundTrip = try JSONDecoder().decode(SavedMascot.self, from: JSONEncoder().encode(stamped))
        XCTAssertEqual(roundTrip.versionInstalledAt, start)
    }

    private func marketplaceResponse(
        version: Int,
        hash: String,
        naturalFacing: String? = nil
    ) throws -> MarketplaceConfigResponse {
        let presentation = naturalFacing.map { #", "presentation": { "naturalFacing": "\#($0)" }"# } ?? ""
        let json = """
        {
          "slug": "foxy",
          "listing_id": "listing-foxy",
          "name": "Foxy",
          "mascot_version": \(version),
          "marketplace_release_content_hash": "\(hash)",
          "marketplace_release_updated_at": "2026-10-20T00:00:00.000Z",
          "delivery": {
            "deliverySchemaVersion": 1,
            "target": "macos",
            "mode": "selected",
            "runtimeGraph": {
              "runtimeGraphSchemaVersion": 1,
              "target": "macos",
              "version": "\(version)",
              "name": "Foxy",
              "initialNode": "idle",
              "autoPlay": true\(presentation),
              "nodes": [{ "id": "idle", "name": "Idle" }],
              "edges": []
            }
          }
        }
        """
        return try JSONDecoder().decode(MarketplaceConfigResponse.self, from: Data(json.utf8))
    }
}
