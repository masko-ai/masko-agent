import XCTest
@testable import masko

@MainActor
final class AppStoreActiveMascotLoggingTests: XCTestCase {
    func testActiveMascotLogSummaryIncludesMarketplaceIdentity() {
        let id = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let mascot = savedMascot(
            id: id,
            name: "Ko (幸)",
            slug: "ko",
            listingId: "444f32f6-0a1a-47d4-bd56-34573eaf6514"
        )

        let summary = AppStore.activeMascotLogSummary(mascot)

        XCTAssertTrue(summary.contains("id=11111111-1111-1111-1111-111111111111"))
        XCTAssertTrue(summary.contains("name=\"Ko (幸)\""))
        XCTAssertTrue(summary.contains("listing_id=\"444f32f6-0a1a-47d4-bd56-34573eaf6514\""))
        XCTAssertTrue(summary.contains("slug=\"ko\""))
        XCTAssertTrue(summary.contains("origin=marketplace"))
    }

    func testActiveMascotLogSummaryIncludesDevIdentity() {
        let mascot = savedMascot(
            name: "Ko Dev",
            slug: "dev:ko-canvas-test",
            listingId: nil
        )

        let summary = AppStore.activeMascotLogSummary(mascot)

        XCTAssertTrue(summary.contains("name=\"Ko Dev\""))
        XCTAssertTrue(summary.contains("listing_id=nil"))
        XCTAssertTrue(summary.contains("slug=\"dev:ko-canvas-test\""))
        XCTAssertTrue(summary.contains("origin=dev"))
    }

    func testActiveMascotLogSummaryHandlesMissingStoredMascot() {
        let id = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

        XCTAssertEqual(
            AppStore.activeMascotLogSummary(nil, fallbackId: id),
            "{id=22222222-2222-2222-2222-222222222222, missing=true}"
        )
    }

    private func savedMascot(
        id: UUID = UUID(),
        name: String,
        slug: String?,
        listingId: String?
    ) -> SavedMascot {
        SavedMascot(
            id: id,
            name: name,
            config: MaskoAnimationConfig(
                version: "1",
                name: name,
                initialNode: "idle",
                autoPlay: true,
                nodes: [
                    MaskoAnimationNode(
                        id: "idle",
                        name: "Idle",
                        transparentThumbnailUrl: nil
                    )
                ],
                edges: [],
                inputs: nil,
                physics: nil
            ),
            addedAt: Date(timeIntervalSince1970: 0),
            templateSlug: slug,
            listingId: listingId,
            mascotVersion: listingId == nil ? nil : 1,
            marketplaceReleaseContentHash: listingId == nil ? nil : "hash",
            previewVideoUrl: listingId == nil ? nil : "https://example.com/preview.mp4"
        )
    }
}
