import XCTest
@testable import masko

final class FirstLaunchTourTests: XCTestCase {
    func testATourPoseNamesTheButtonItLights() {
        XCTAssertEqual(FirstLaunchTour.PoseCue(node: "tour:agents"), .init(node: "tour:agents"))
        XCTAssertEqual(FirstLaunchTour.PoseCue(node: "tour:settings")?.item, .settingsMenu)
        XCTAssertEqual(FirstLaunchTour.PoseCue(node: "tour:connect")?.waits, false)
    }

    func testWaitOpensTheButtonAndWaits() {
        let cue = FirstLaunchTour.PoseCue(node: "tour:connect:wait")
        XCTAssertEqual(cue?.item, .connectMenu)
        XCTAssertEqual(cue?.waits, true)
    }

    func testMenuOnlyOpensTheDial() {
        let cue = FirstLaunchTour.PoseCue(node: "tour:menu")
        XCTAssertNotNil(cue)
        XCTAssertNil(cue?.item)
    }

    func testOtherPosesAskForNothing() {
        XCTAssertNil(FirstLaunchTour.PoseCue(node: "idle"))
        XCTAssertNil(FirstLaunchTour.PoseCue(node: "tour-p1"))
        XCTAssertNil(FirstLaunchTour.PoseCue(node: "tour:size"))
        XCTAssertNil(FirstLaunchTour.PoseCue(node: "tour"))
    }

    // The Connect step: connecting Claude Code runs its command line tool,
    // which takes a few seconds. The tour answered after 0.7 s, so the
    // mascot said "No rush" to someone who had just connected.
    func testTheTourWaitsWhileTheChosenAgentIsStillConnecting() {
        XCTAssertTrue(FirstLaunchTour.ConnectWait.continues(hasOutcome: false, connecting: true, sinceChoice: 3))
        XCTAssertTrue(FirstLaunchTour.ConnectWait.continues(hasOutcome: false, connecting: false, sinceChoice: 0.3))
    }

    func testTheTourAnswersAsSoonAsTheOutcomeArrives() {
        XCTAssertFalse(FirstLaunchTour.ConnectWait.continues(hasOutcome: true, connecting: true, sinceChoice: 0.1))
    }

    func testTheTourDoesNotWaitWhenNothingIsConnecting() {
        XCTAssertFalse(FirstLaunchTour.ConnectWait.continues(hasOutcome: false, connecting: false, sinceChoice: 0.8))
    }

    func testTheTourNeverWaitsForeverOnAStuckConnection() {
        XCTAssertFalse(FirstLaunchTour.ConnectWait.continues(
            hasOutcome: false, connecting: true, sinceChoice: FirstLaunchTour.ConnectWait.limitSeconds
        ))
    }
}
