import XCTest
@testable import masko

final class KoMascotIdentityTests: XCTestCase {
    func testDevKoSlugMatchesInDebugBuilds() {
        #if DEBUG
        XCTAssertTrue(KoMascotIdentity.matches(listingId: nil, slug: "dev:ko"))
        #else
        XCTAssertFalse(KoMascotIdentity.matches(listingId: nil, slug: "dev:ko"))
        #endif
    }

    func testKoVisibleNameMatchesWhenListingAndSlugAreMissing() {
        let matches = KoMascotIdentity.matches(
            listingId: nil,
            slug: nil,
            visibleName: "Ko (幸) - Papercraft Kitsune"
        )

        #if DEBUG
        XCTAssertTrue(matches)
        #else
        XCTAssertFalse(matches)
        #endif
    }

    func testSimilarVisibleNameDoesNotMatchKo() {
        XCTAssertFalse(KoMascotIdentity.matches(listingId: nil, slug: nil, visibleName: "Koko"))
    }
}
