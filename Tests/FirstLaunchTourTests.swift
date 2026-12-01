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
}
