import XCTest
@testable import masko

final class OverlayManagerStartupTests: XCTestCase {
    @MainActor
    func testStartupMascotPrefersKoWhenAvailable() {
        let other = SavedMascot(
            id: UUID(),
            name: "Other",
            config: makeConfig(name: "Other"),
            addedAt: Date(),
            templateSlug: "other",
            listingId: "listing-other"
        )
        let ko = SavedMascot(
            id: UUID(),
            name: "Ko",
            config: makeConfig(name: "Ko"),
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
            config: makeConfig(name: "First"),
            addedAt: Date(),
            templateSlug: "first",
            listingId: "listing-first"
        )
        let second = SavedMascot(
            id: UUID(),
            name: "Second",
            config: makeConfig(name: "Second"),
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
            config: makeConfig(name: "Legacy Local"),
            addedAt: Date(),
            templateSlug: "legacy-local",
            listingId: nil
        )

        let chosen = OverlayManager.startupMascotConfig(from: [legacyLocal])

        XCTAssertNil(chosen)
    }

    private func makeConfig(name: String) -> MaskoAnimationConfig {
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
    }
}
