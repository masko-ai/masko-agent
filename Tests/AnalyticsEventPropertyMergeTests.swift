import XCTest
@testable import masko

final class AnalyticsEventPropertyMergeTests: XCTestCase {
    func testVisibleAndSelectedMascotIdentitiesUseSeparateNamespaces() {
        let selectedId = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let visibleId = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!

        let properties = AnalyticsService.mascotIdentityEventProperties(
            selected: MascotAnalyticsIdentity(
                name: "Selected",
                id: selectedId,
                listingId: "selected-listing"
            ),
            visible: MascotAnalyticsIdentity(
                name: "Visible",
                id: visibleId,
                listingId: "visible-listing"
            )
        )

        XCTAssertEqual(properties["mascot_name"] as? String, "Visible")
        XCTAssertEqual(properties["active_mascot_id"] as? String, visibleId.uuidString)
        XCTAssertEqual(
            properties["active_mascot_listing_id"] as? String,
            "visible-listing"
        )
        XCTAssertEqual(properties["selected_mascot_name"] as? String, "Selected")
        XCTAssertEqual(properties["selected_mascot_id"] as? String, selectedId.uuidString)
        XCTAssertEqual(
            properties["selected_mascot_listing_id"] as? String,
            "selected-listing"
        )
    }

    func testEventMascotIdentityWinsOverSelectedAndVisibleIdentity() {
        let merged = AnalyticsService.mergeEventProperties(
            identity: [
                "mascot_name": "Dumple",
                "active_mascot_listing_id": "dumple-listing",
                "device": "macos_desktop",
            ],
            event: [
                "mascot_name": "Manon",
                "listing_id": "manon-listing",
            ]
        )

        XCTAssertEqual(merged["mascot_name"] as? String, "Manon")
        XCTAssertEqual(merged["listing_id"] as? String, "manon-listing")
        XCTAssertEqual(
            merged["active_mascot_listing_id"] as? String,
            "dumple-listing"
        )
        XCTAssertEqual(merged["device"] as? String, "macos_desktop")
    }

    func testEveryEventSaysItComesFromMaskoAgent() {
        let plain = AnalyticsService.mergeEventProperties(identity: [:], event: ["k": "v"])
        XCTAssertEqual(plain["product"] as? String, "masko_agent")

        // An event cannot pass itself off as Masko for Mac.
        let overridden = AnalyticsService.mergeEventProperties(
            identity: ["product": "masko_agent"],
            event: ["product": "masko_desktop"]
        )
        XCTAssertEqual(overridden["product"] as? String, "masko_agent")
    }
}
