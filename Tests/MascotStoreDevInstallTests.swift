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

        let saved = store.addOrUpdateFromDev(config: MascotFixtures.emptyConfig(name: "Watermelon Axolotl"), slug: "Watermelon Axolotl")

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
            config: MascotFixtures.emptyConfig(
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
        let marketplace = MascotFixtures.savedMascot(name: "Watermelon Axolotl", slug: "watermelon-axolotl", listingId: "listing-1")
        LocalStorage.save([marketplace], to: "mascots.json")
        let store = MascotStore()

        _ = store.addOrUpdateFromDev(config: MascotFixtures.emptyConfig(name: "Watermelon Axolotl"), slug: "Watermelon Axolotl")
        _ = store.addOrUpdateFromDev(config: MascotFixtures.emptyConfig(name: "Watermelon Axolotl Updated"), slug: "Watermelon Axolotl")

        XCTAssertEqual(store.mascots.count, 2)
        XCTAssertEqual(store.mascots.first?.name, "Watermelon Axolotl Updated")
        XCTAssertEqual(store.mascots.first?.templateSlug, "dev:watermelon-axolotl")
        XCTAssertTrue(store.mascots.contains { $0.id == marketplace.id && $0.templateSlug == "watermelon-axolotl" })
    }

    func testRemoveOneDevMascotLeavesOtherMascots() {
        LocalStorage.save([
            MascotFixtures.savedMascot(name: "Marketplace Same Name", slug: "same-name", listingId: "listing-1"),
            MascotFixtures.savedMascot(name: "Dev One", slug: "dev:one"),
            MascotFixtures.savedMascot(name: "Dev Two", slug: "dev:two"),
            MascotFixtures.savedMascot(name: "Community", slug: "community")
        ], to: "mascots.json")
        let store = MascotStore()

        let removed = store.removeDevMascots(slug: "one", name: nil)

        XCTAssertEqual(removed, 1)
        XCTAssertEqual(Set(store.mascots.compactMap(\.templateSlug)), ["same-name", "dev:two"])
    }

    func testRemoveAllDevMascotsLeavesMarketplaceMascots() {
        LocalStorage.save([
            MascotFixtures.savedMascot(name: "Marketplace", slug: "watermelon-axolotl", listingId: "listing-1"),
            MascotFixtures.savedMascot(name: "Dev One", slug: "dev:one"),
            MascotFixtures.savedMascot(name: "Dev Two", slug: "dev:two"),
            MascotFixtures.savedMascot(name: "Community", slug: "community")
        ], to: "mascots.json")
        let store = MascotStore()

        let removed = store.removeDevMascots(slug: nil, name: nil)

        XCTAssertEqual(removed, 2)
        XCTAssertEqual(Set(store.mascots.compactMap(\.templateSlug)), ["watermelon-axolotl"])
    }

    func testStorePrunesLegacyLocalMascotsOnLoad() {
        LocalStorage.save([
            MascotFixtures.savedMascot(name: "Marketplace", slug: "marketplace", listingId: "listing-1"),
            MascotFixtures.savedMascot(name: "Dev One", slug: "dev:one"),
            MascotFixtures.savedMascot(name: "Bundled", slug: "masko"),
            MascotFixtures.savedMascot(name: "Community", slug: "community"),
            MascotFixtures.savedMascot(name: "Raw Push", slug: nil)
        ], to: "mascots.json")

        let store = MascotStore()

        XCTAssertEqual(Set(store.mascots.compactMap(\.templateSlug)), ["marketplace", "dev:one"])
    }
}
