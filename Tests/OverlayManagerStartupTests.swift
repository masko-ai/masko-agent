import XCTest
@testable import masko

final class OverlayManagerStartupTests: XCTestCase {
    @MainActor
    func testStartupMascotPrefersKoWhenAvailable() {
        let other = SavedMascot(
            id: UUID(),
            name: "Other",
            config: MascotFixtures.idleOnly(name: "Other"),
            addedAt: Date(),
            templateSlug: "other",
            listingId: "listing-other"
        )
        let ko = SavedMascot(
            id: UUID(),
            name: "Ko",
            config: MascotFixtures.idleOnly(name: "Ko"),
            addedAt: Date(),
            templateSlug: "ko",
            listingId: KoMascotIdentity.productionListingId
        )

        let chosen = OverlayManager.startupMascotConfig(from: [other, ko])

        XCTAssertEqual(chosen?.name, "Ko")
    }

    @MainActor
    func testStartupMascotFallsBackToFirstMarketplaceMascotWhenNoKo() {
        let first = SavedMascot(
            id: UUID(),
            name: "First",
            config: MascotFixtures.idleOnly(name: "First"),
            addedAt: Date(),
            templateSlug: "first",
            listingId: "listing-first"
        )
        let second = SavedMascot(
            id: UUID(),
            name: "Second",
            config: MascotFixtures.idleOnly(name: "Second"),
            addedAt: Date(),
            templateSlug: "second",
            listingId: "listing-second"
        )

        let chosen = OverlayManager.startupMascotConfig(from: [first, second])

        XCTAssertEqual(chosen?.name, "First")
    }

    @MainActor
    func testStartupMascotIgnoresLegacyLocalMascots() {
        let legacyLocal = SavedMascot(
            id: UUID(),
            name: "Legacy Local",
            config: MascotFixtures.idleOnly(name: "Legacy Local"),
            addedAt: Date(),
            templateSlug: "legacy-local",
            listingId: nil
        )

        let chosen = OverlayManager.startupMascotConfig(from: [legacyLocal])

        XCTAssertNil(chosen)
    }
}
