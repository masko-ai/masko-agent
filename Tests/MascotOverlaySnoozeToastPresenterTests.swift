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

    func testTitleSaysWhyTheMascotLeft() {
        XCTAssertEqual(MascotOverlaySnoozeToastPresenter.title(for: .snoozed(minutes: 60)), "Snoozed for 1 hour")
        XCTAssertEqual(MascotOverlaySnoozeToastPresenter.title(for: .hidden), "Hidden")
    }

    func testEveryNoticeSaysWhereToBringTheMascotBackFrom() {
        XCTAssertEqual(
            MascotOverlaySnoozeToastPresenter.wayBack,
            "Bring me back from the Masko icon in the menu bar"
        )
    }

    func testNoticeIsCenteredOnTheMascotWhenThereIsRoom() {
        let frame = MascotOverlaySnoozeToastPresenter.frame(
            size: CGSize(width: 400, height: 110),
            over: CGRect(x: 600, y: 400, width: 200, height: 200),
            within: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        XCTAssertEqual(frame, CGRect(x: 500, y: 445, width: 400, height: 110))
    }

    func testNoticeStaysOnScreenWhenTheMascotSitsInACorner() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let inset = MascotOverlaySnoozeToastPresenter.cardInset
        let frame = MascotOverlaySnoozeToastPresenter.frame(
            size: CGSize(width: 400, height: 110),
            over: CGRect(x: 1300, y: 0, width: 140, height: 140),
            within: screen
        )
        // The card is the panel without its clear margin.
        let card = frame.insetBy(dx: inset, dy: inset)
        XCTAssertTrue(screen.contains(card), "card \(card) leaves the screen")
        XCTAssertEqual(frame.size, CGSize(width: 400, height: 110))
    }

    func testNoticeKeepsItsPlaceWithoutAScreen() {
        let frame = MascotOverlaySnoozeToastPresenter.frame(
            size: CGSize(width: 400, height: 110),
            over: CGRect(x: 1300, y: 0, width: 140, height: 140),
            within: nil
        )
        XCTAssertEqual(frame.origin, CGPoint(x: 1170, y: 15))
    }
}
