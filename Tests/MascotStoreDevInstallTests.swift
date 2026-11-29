import XCTest
@testable import masko

final class MascotStoreDevInstallTests: XCTestCase {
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

    func testDevInstallUsesDevSlugAndNoMarketplaceMetadata() throws {
        LocalStorage.save([SavedMascot](), to: "mascots.json")
        let store = MascotStore()

        let saved = store.addOrUpdateFromDev(config: config(name: "Watermelon Axolotl"), slug: "Watermelon Axolotl")

        XCTAssertEqual(saved.templateSlug, "dev:watermelon-axolotl")
        XCTAssertNil(saved.listingId)
        XCTAssertNil(saved.mascotVersion)
        XCTAssertNil(saved.marketplaceReleaseContentHash)
        XCTAssertNil(saved.previewVideoUrl)

        let persisted = try XCTUnwrap(LocalStorage.load([SavedMascot].self, from: "mascots.json"))
        XCTAssertEqual(persisted.map(\.templateSlug), ["dev:watermelon-axolotl"])
    }

    func testDevInstallPersistsPresentationFacingMetadata() throws {
        LocalStorage.save([SavedMascot](), to: "mascots.json")
        let store = MascotStore()

        let saved = store.addOrUpdateFromDev(
            config: config(
                name: "Facing Mascot",
                presentation: MascotPresentationConfig(naturalFacing: .right)
            ),
            slug: "facing"
        )

        XCTAssertEqual(saved.config.presentation?.naturalFacing, .right)

        let persisted = try XCTUnwrap(LocalStorage.load([SavedMascot].self, from: "mascots.json"))
        XCTAssertEqual(persisted.first?.config.presentation?.naturalFacing, .right)
    }

    func testReinstallingDevSlugReplacesOnlyMatchingDevMascot() {
        let marketplace = savedMascot(name: "Watermelon Axolotl", slug: "watermelon-axolotl", listingId: "listing-1")
        LocalStorage.save([marketplace], to: "mascots.json")
        let store = MascotStore()

        _ = store.addOrUpdateFromDev(config: config(name: "Watermelon Axolotl"), slug: "Watermelon Axolotl")
        _ = store.addOrUpdateFromDev(config: config(name: "Watermelon Axolotl Updated"), slug: "Watermelon Axolotl")

        XCTAssertEqual(store.mascots.count, 2)
        XCTAssertEqual(store.mascots.first?.name, "Watermelon Axolotl Updated")
        XCTAssertEqual(store.mascots.first?.templateSlug, "dev:watermelon-axolotl")
        XCTAssertTrue(store.mascots.contains { $0.id == marketplace.id && $0.templateSlug == "watermelon-axolotl" })
    }

    func testRemoveOneDevMascotLeavesOtherMascots() {
        LocalStorage.save([
            savedMascot(name: "Marketplace Same Name", slug: "same-name", listingId: "listing-1"),
            savedMascot(name: "Dev One", slug: "dev:one"),
            savedMascot(name: "Dev Two", slug: "dev:two"),
            savedMascot(name: "Community", slug: "community")
        ], to: "mascots.json")
        let store = MascotStore()

        let removed = store.removeDevMascots(slug: "one", name: nil)

        XCTAssertEqual(removed, 1)
        XCTAssertEqual(Set(store.mascots.compactMap(\.templateSlug)), ["same-name", "dev:two"])
    }

    func testRemoveAllDevMascotsLeavesMarketplaceMascots() {
        LocalStorage.save([
            savedMascot(name: "Marketplace", slug: "watermelon-axolotl", listingId: "listing-1"),
            savedMascot(name: "Dev One", slug: "dev:one"),
            savedMascot(name: "Dev Two", slug: "dev:two"),
            savedMascot(name: "Community", slug: "community")
        ], to: "mascots.json")
        let store = MascotStore()

        let removed = store.removeDevMascots(slug: nil, name: nil)

        XCTAssertEqual(removed, 2)
        XCTAssertEqual(Set(store.mascots.compactMap(\.templateSlug)), ["watermelon-axolotl"])
    }

    func testStorePrunesLegacyLocalMascotsOnLoad() {
        LocalStorage.save([
            savedMascot(name: "Marketplace", slug: "marketplace", listingId: "listing-1"),
            savedMascot(name: "Dev One", slug: "dev:one"),
            savedMascot(name: "Bundled", slug: "masko"),
            savedMascot(name: "Community", slug: "community"),
            savedMascot(name: "Raw Push", slug: nil)
        ], to: "mascots.json")

        let store = MascotStore()

        XCTAssertEqual(Set(store.mascots.compactMap(\.templateSlug)), ["marketplace", "dev:one"])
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

    private func config(
        name: String,
        presentation: MascotPresentationConfig? = nil
    ) -> MaskoAnimationConfig {
        MaskoAnimationConfig(
            version: "1",
            name: name,
            initialNode: "idle",
            autoPlay: true,
            nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil)],
            edges: [],
            inputs: nil,
            physics: nil,
            presentation: presentation
        )
    }
}
