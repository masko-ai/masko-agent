import XCTest
@testable import masko

@MainActor
final class MascotStoreRevokedRemovalTests: XCTestCase {
    override func setUp() {
        super.setUp()
        cleanup()
    }

    override func tearDown() {
        cleanup()
        super.tearDown()
    }

    func testRemovesRevokedMarketplaceMascotAndPersists() throws {
        LocalStorage.save([
            savedMascot(name: "Mittens", slug: "mittens", listingId: "listing-mittens"),
            savedMascot(name: "Ko", slug: "ko", listingId: "listing-ko")
        ], to: "mascots.json")
        let store = MascotStore()
        let revoked = try XCTUnwrap(store.mascots.first(where: { $0.templateSlug == "mittens" }))

        store.removeRevokedMarketplaceMascot(id: revoked.id)

        XCTAssertEqual(store.mascots.map(\.templateSlug), ["ko"])
        let reloaded = MascotStore()
        XCTAssertEqual(reloaded.mascots.map(\.templateSlug), ["ko"])
    }

    func testIgnoresNonMarketplaceMascots() throws {
        LocalStorage.save([
            savedMascot(name: "Dev Canvas", slug: "dev:canvas-test", listingId: nil),
            savedMascot(name: "Ko", slug: "ko", listingId: "listing-ko")
        ], to: "mascots.json")
        let store = MascotStore()
        let dev = try XCTUnwrap(store.mascots.first(where: { $0.templateSlug == "dev:canvas-test" }))

        store.removeRevokedMarketplaceMascot(id: dev.id)

        XCTAssertEqual(
            Set(store.mascots.compactMap(\.templateSlug)),
            ["dev:canvas-test", "ko"]
        )
    }

    func testIgnoresUnknownMascotId() {
        LocalStorage.save([
            savedMascot(name: "Ko", slug: "ko", listingId: "listing-ko")
        ], to: "mascots.json")
        let store = MascotStore()

        store.removeRevokedMarketplaceMascot(id: UUID())

        XCTAssertEqual(store.mascots.map(\.templateSlug), ["ko"])
    }

    private func cleanup() {
        UserDefaults.app.removeObject(forKey: "auth_user_id")
        try? FileManager.default.removeItem(
            at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json")
        )
    }

    private func savedMascot(
        name: String,
        slug: String?,
        listingId: String? = nil
    ) -> SavedMascot {
        SavedMascot(
            id: UUID(),
            name: name,
            config: config(name: name),
            addedAt: Date(),
            templateSlug: slug,
            listingId: listingId,
            mascotVersion: listingId == nil ? nil : 7,
            marketplaceReleaseContentHash: listingId == nil ? nil : "hash",
            previewVideoUrl: listingId == nil ? nil : "https://example.com/preview.mp4"
        )
    }

    private func config(name: String) -> MaskoAnimationConfig {
        MaskoAnimationConfig(
            version: "1",
            name: name,
            initialNode: "idle",
            autoPlay: true,
            nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil)],
            edges: [],
            inputs: nil,
            physics: nil
        )
    }
}
