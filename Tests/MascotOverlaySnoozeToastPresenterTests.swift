import XCTest
@testable import masko

@MainActor
final class MascotOverlaySnoozeToastPresenterTests: XCTestCase {
    func testMessageForIndefiniteSnooze() {
        XCTAssertEqual(MascotOverlaySnoozeToastPresenter.message(for: 0), "Snoozed")
    }

    func testMessageForMinuteSnooze() {
        XCTAssertEqual(MascotOverlaySnoozeToastPresenter.message(for: 15), "Snoozed for 15 min")
    }

    func testMessageForSingleHourSnooze() {
        XCTAssertEqual(MascotOverlaySnoozeToastPresenter.message(for: 60), "Snoozed for 1 hour")
    }

    func testMessageForMultipleHoursSnooze() {
        XCTAssertEqual(MascotOverlaySnoozeToastPresenter.message(for: 120), "Snoozed for 2 hours")
    }
}
