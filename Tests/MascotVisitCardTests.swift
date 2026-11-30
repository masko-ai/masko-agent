import XCTest
@testable import masko

/// A visit's message is shown on the mascot's own question card.
@MainActor
final class MascotVisitCardTests: XCTestCase {
    private func visit(address: String?) -> MascotVisit {
        MascotVisit(id: "v1", fromName: "Test friend", fromAddress: address,
                    mascotLink: nil, message: "Hi", voiceClipUrl: nil)
    }

    func testCardOffersReportOnlyWhenTheSenderHasAnAddress() {
        XCTAssertEqual(MascotVisitorPresenter.cardOptions(for: visit(address: "friend")), ["OK", "Report"])
        XCTAssertEqual(MascotVisitorPresenter.cardOptions(for: visit(address: nil)), ["OK"])
        XCTAssertEqual(MascotVisitorPresenter.cardHeader(for: visit(address: "friend")), "Test friend @friend")
    }

    func testCardAnswersBecomeVisitAnswers() {
        let v = visit(address: "friend")
        XCTAssertEqual(MascotVisitorPresenter.answer(from: .answered("OK"), for: v), .ok)
        XCTAssertEqual(MascotVisitorPresenter.answer(from: .answered("Report"), for: v), .report)
        XCTAssertEqual(MascotVisitorPresenter.answer(from: .answered("  see you soon "), for: v), .reply("see you soon"))
        XCTAssertEqual(MascotVisitorPresenter.answer(from: .answered("Report"), for: visit(address: nil)), .reply("Report"))
        XCTAssertEqual(MascotVisitorPresenter.answer(from: .noAnswer, for: v), .timedOut)
        XCTAssertEqual(MascotVisitorPresenter.answer(from: .dismissed, for: v), .timedOut)
    }
}
