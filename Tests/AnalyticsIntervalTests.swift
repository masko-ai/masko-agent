import XCTest
@testable import masko

final class AnalyticsIntervalTests: XCTestCase {
    func testExpectedAnalyticsIntervalIsPreserved() {
        let result = AnalyticsService.boundedAnalyticsInterval(elapsed: 60, maximum: 120)

        XCTAssertEqual(result.counted, 60)
        XCTAssertEqual(result.discarded, 0)
    }

    func testDelayedAnalyticsIntervalIsCappedAndReported() {
        let result = AnalyticsService.boundedAnalyticsInterval(elapsed: 3_600, maximum: 120)

        XCTAssertEqual(result.counted, 120)
        XCTAssertEqual(result.discarded, 3_480)
    }

    func testNegativeAnalyticsIntervalDoesNotAccrueTime() {
        let result = AnalyticsService.boundedAnalyticsInterval(elapsed: -10, maximum: 120)

        XCTAssertEqual(result.counted, 0)
        XCTAssertEqual(result.discarded, 0)
    }

    func testClicksAndJumpsAreHumanActivity() {
        for event: AnalyticsEvent in [
            .jumpedToAgent,
            .appLifecycleChanged,
            .radialMenuActionSelected,
            .updateBannerClicked,
            .soundMuteChanged,
            .loginItemChanged,
        ] {
            XCTAssertTrue(AnalyticsService.isHumanActivityEvent(event, properties: [:]), event.rawValue)
        }
    }

    func testDebugLifecycleChangesAreNotHumanActivity() {
        XCTAssertFalse(
            AnalyticsService.isHumanActivityEvent(.appLifecycleChanged, properties: ["source": "debug_api"])
        )
        XCTAssertTrue(
            AnalyticsService.isHumanActivityEvent(.appLifecycleChanged, properties: ["source": "radial_menu"])
        )
    }

    func testADismissedPermissionIsNotHumanActivity() {
        XCTAssertFalse(
            AnalyticsService.isHumanActivityEvent(
                .permissionDismissed,
                properties: ["reason": "dismissed"]
            )
        )
    }
}
