import XCTest
@testable import masko

/// How the mascot moves for an agent: what the canvas offers, the maths of
/// pointing, and the local MCP tools that drive it.
@MainActor
final class MascotDirectorTests: XCTestCase {
    /// idle, a right walk loop entered on action::walkRight, a left walk loop
    /// entered on action::walkLeft, and a pointing loop entered on
    /// action::point whose clip touches with the right hand.
    private func canvas() throws -> MaskoAnimationConfig {
        let json = """
        {"version":"1","name":"Test","initialNode":"idle","autoPlay":true,
         "nodes":[{"id":"idle","name":"idle"},{"id":"walk-r","name":"walk-r"},{"id":"walk-l","name":"walk-l"},{"id":"point","name":"point"}],
         "edges":[
          {"id":"loop-idle","source":"idle","target":"idle","isLoop":true,"duration":4,"videos":{}},
          {"id":"enter-r","source":"idle","target":"walk-r","isLoop":false,"duration":2,"videos":{},"conditions":[{"input":"action::walkRight","op":"==","value":true}]},
          {"id":"loop-r","source":"walk-r","target":"walk-r","isLoop":true,"duration":4,"videos":{},
           "motionTimeline":{"travel":[{"t":0,"x":0},{"t":4,"x":0.8}]}},
          {"id":"enter-l","source":"idle","target":"walk-l","isLoop":false,"duration":2,"videos":{},"conditions":[{"input":"action::walkLeft","op":"==","value":true}]},
          {"id":"loop-l","source":"walk-l","target":"walk-l","isLoop":true,"duration":4,"videos":{},
           "motionTimeline":{"travel":[{"t":0,"x":0},{"t":4,"x":-0.8}]}},
          {"id":"enter-p","source":"idle","target":"point","isLoop":false,"duration":3,"videos":{},"conditions":[{"input":"action::point","op":"==","value":true}],
           "motionTimeline":{"moments":[{"t":2.1,"name":"touch","part":"hand_right"}]},"motionUrl":"https://example.com/m.json"}
         ]}
        """
        return try JSONDecoder().decode(MaskoAnimationConfig.self, from: Data(json.utf8))
    }

    func testTheCanvasWalksBothWaysAndFits() throws {
        let config = try canvas()
        let walks = MascotDirector.walks(in: config)
        XCTAssertEqual(walks.right, MascotDirector.Walk(input: "action::walkRight", node: "walk-r", speed: 0.2))
        XCTAssertEqual(walks.left, MascotDirector.Walk(input: "action::walkLeft", node: "walk-l", speed: -0.2))
        let fit = try XCTUnwrap(MascotDirector.fit("action::point", part: nil, moment: nil, in: config))
        XCTAssertEqual(fit.time, 2.1)
        XCTAssertEqual(fit.part, "hand_right")
        XCTAssertEqual(MascotDirector.animations(in: config), ["point", "walkLeft", "walkRight"])
    }

    func testTheFitUsesTheClipIntoThePose() throws {
        let json = """
        {"version":"1","name":"Bolt","initialNode":"idle","autoPlay":true,
         "nodes":[{"id":"idle","name":"idle"},{"id":"point-right","name":"point-right"}],
         "edges":[
          {"id":"return-point-right","source":"point-right","target":"idle","isLoop":false,"duration":3,"videos":{},
           "conditions":[{"input":"behavior::rest","op":"==","value":true}],
           "motionTimeline":{"moments":[{"t":0.3,"name":"touch","part":"right_hand"}]}},
          {"id":"loop-point-right","source":"point-right","target":"point-right","isLoop":true,"duration":4,"videos":{},
           "motionTimeline":{"moments":[{"t":3,"name":"touch","part":"right_hand"}]}},
          {"id":"enter-point-right","source":"idle","target":"point-right","isLoop":false,"duration":3,"videos":{},
           "conditions":[{"input":"action::pointRight","op":"==","value":true}],
           "motionTimeline":{"moments":[{"t":2.08,"name":"touch","part":"hand_right"}]}}
         ]}
        """
        let config = try JSONDecoder().decode(MaskoAnimationConfig.self, from: Data(json.utf8))
        // The clip back to rest also shows a touch, but it is no way into
        // the pointing pose: the fit takes the clip into it.
        let fit = try XCTUnwrap(MascotDirector.fit("action::pointRight", part: nil, moment: nil, in: config))
        XCTAssertEqual(fit.edgeId, "enter-point-right")
        XCTAssertEqual(fit.time, 2.08)
    }

    /// Bolt-like canvas: a pointing pose whose clip touches with the right
    /// hand, and a jump whose clip lands on both feet.
    private func fitCanvas() throws -> MaskoAnimationConfig {
        let json = """
        {"version":"1","name":"Bolt","initialNode":"idle","autoPlay":true,
         "nodes":[{"id":"idle","name":"idle"},{"id":"point-right","name":"point-right"},{"id":"point-left","name":"point-left"},{"id":"hop","name":"hop"}],
         "edges":[
          {"id":"enter-point-right","source":"idle","target":"point-right","isLoop":false,"duration":3,"videos":{},
           "conditions":[{"input":"action::pointRight","op":"==","value":true}],
           "motionTimeline":{"moments":[{"t":2.08,"name":"touch","part":"right_hand"}]}},
          {"id":"enter-point-left","source":"idle","target":"point-left","isLoop":false,"duration":3,"videos":{},
           "conditions":[{"input":"action::pointLeft","op":"==","value":true}]},
          {"id":"enter-hop","source":"idle","target":"hop","isLoop":false,"duration":2.5,"videos":{},
           "conditions":[{"input":"action::hop","op":"==","value":true}],
           "motionTimeline":{"moments":[{"t":0.6,"name":"takeoff"},{"t":1.4,"name":"landing","part":"left_foot"}]}}
         ]}
        """
        return try JSONDecoder().decode(MaskoAnimationConfig.self, from: Data(json.utf8))
    }

    func testAFitTakesTheFirstMomentAndItsPart() throws {
        let fit = try XCTUnwrap(MascotDirector.fit("action::pointRight", part: nil, moment: nil, in: try fitCanvas()))
        XCTAssertEqual(fit.edgeId, "enter-point-right")
        XCTAssertEqual(fit.time, 2.08)
        XCTAssertEqual(fit.part, "right_hand")
        XCTAssertEqual(fit.moment, "touch")
        XCTAssertEqual(fit.node, "point-right")
    }

    func testAFitCanAskForAnotherMomentOrPart() throws {
        let config = try fitCanvas()
        let landing = try XCTUnwrap(MascotDirector.fit("action::hop", part: nil, moment: "landing", in: config))
        XCTAssertEqual(landing.time, 1.4)
        XCTAssertEqual(landing.part, "left_foot")
        let feet = try XCTUnwrap(MascotDirector.fit("action::hop", part: "right_foot", moment: "landing", in: config))
        XCTAssertEqual(feet.part, "right_foot")
        // A part without a moment: where it is once the pose is reached.
        let held = try XCTUnwrap(MascotDirector.fit("action::hop", part: "laptop", moment: nil, in: config))
        XCTAssertEqual(held.time, 2.5)
        XCTAssertNil(held.moment)
        XCTAssertNil(MascotDirector.fit("action::hop", part: nil, moment: "touch", in: config))
        XCTAssertEqual(MascotDirector.moments(of: "action::hop", in: config), ["takeoff", "landing"])
    }

    func testAnAnimationWithoutMomentsFitsTheWholeMascotInItsPose() throws {
        let fit = try XCTUnwrap(MascotDirector.fit("action::pointLeft", part: nil, moment: nil, in: try fitCanvas()))
        XCTAssertNil(fit.part)
        XCTAssertNil(fit.moment)
        XCTAssertEqual(fit.time, 3)
    }

    func testWithNothingToFitItStandsBesideTheTarget() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 950)
        // Room on the left: it stands left of the target.
        XCTAssertEqual(MascotDirector.origin(beside: CGPoint(x: 700, y: 500), side: 200, visible: screen), CGPoint(x: 490, y: 400))
        // At the left edge: it stands on the right.
        XCTAssertEqual(MascotDirector.origin(beside: CGPoint(x: 100, y: 500), side: 200, visible: screen), CGPoint(x: 110, y: 400))
    }

    func testAnAgentCanPlayTheCanvasMoodsButNotRestOrBeingHeld() throws {
        let json = """
        {"version":"1","name":"Bolt","initialNode":"idle","autoPlay":true,
         "nodes":[{"id":"idle","name":"idle"},{"id":"celebrate","name":"celebrate"},{"id":"held","name":"held"},{"id":"point","name":"point"}],
         "edges":[
          {"id":"enter-celebrate","source":"idle","target":"celebrate","isLoop":false,"duration":3,"videos":{},
           "conditions":[{"input":"behavior::celebrate","op":"==","value":true}]},
          {"id":"enter-held","source":"idle","target":"held","isLoop":false,"duration":3,"videos":{},
           "conditions":[{"input":"behavior::heldContact","op":"==","value":true}]},
          {"id":"return","source":"celebrate","target":"idle","isLoop":false,"duration":3,"videos":{},
           "conditions":[{"input":"behavior::rest","op":"==","value":true}]},
          {"id":"enter-point","source":"idle","target":"point","isLoop":false,"duration":3,"videos":{},
           "conditions":[{"input":"action::pointRight","op":"==","value":true}]}
         ]}
        """
        let config = try JSONDecoder().decode(MaskoAnimationConfig.self, from: Data(json.utf8))
        XCTAssertEqual(MascotDirector.animations(in: config), ["celebrate", "pointRight"])
        XCTAssertEqual(MascotDirector.inputName(for: "celebrate", in: config), "behavior::celebrate")
        XCTAssertEqual(MascotDirector.inputName(for: "pointRight", in: config), "action::pointRight")
        XCTAssertNil(MascotDirector.inputName(for: "heldContact", in: config))
        XCTAssertNil(MascotDirector.inputName(for: "rest", in: config))
    }

    func testAMomentWithoutAPartUsesThePartItImplies() {
        let parts: [String: Any] = [
            "whole": ["role": "whole"], "left_hand": ["role": "points"], "right_foot": ["role": "touches_ground"],
            "left_foot": ["role": "touches_ground"], "eyes": ["role": "eyes"],
        ]
        XCTAssertEqual(MascotDirector.impliedPart(for: "landing", in: parts), "left_foot")
        XCTAssertEqual(MascotDirector.impliedPart(for: "takeoff", in: parts), "left_foot")
        XCTAssertEqual(MascotDirector.impliedPart(for: "touch", in: parts), "left_hand")
        XCTAssertNil(MascotDirector.impliedPart(for: "turn", in: parts))
        XCTAssertNil(MascotDirector.impliedPart(for: nil, in: parts))
    }

    func testTheMirroredAnimationIsFoundByName() throws {
        let config = try fitCanvas()
        XCTAssertEqual(MascotDirector.mirrored("action::pointRight", in: config), "action::pointLeft")
        XCTAssertNil(MascotDirector.mirrored("action::hop", in: config))
    }

    func testTheFinderMatchesTextLikeAPersonWould() {
        let elements = [
            ScreenElement(role: "AXStaticText", label: "Créer", frame: CGRect(x: 60, y: 80, width: 40, height: 16)),
            ScreenElement(role: "AXButton", label: "Créer", frame: CGRect(x: 20, y: 74, width: 300, height: 28)),
            ScreenElement(role: "AXButton", label: "Créer un projet", frame: CGRect(x: 20, y: 300, width: 160, height: 28)),
            ScreenElement(role: "AXLink", label: "Recréer", frame: CGRect(x: 20, y: 400, width: 80, height: 20)),
            ScreenElement(role: "AXButton", label: "Créer", frame: CGRect(x: -900, y: 80, width: 40, height: 16)),
        ]
        let screen = [CGRect(x: 0, y: 0, width: 1512, height: 982)]
        let found = ScreenElementFinder.rank(elements, for: "creer", visible: screen)
        // Exact button first, then exact text, then the prefix, then the
        // substring; off-screen dropped.
        XCTAssertEqual(found.map(\.label), ["Créer", "Créer", "Créer un projet", "Recréer"])
        XCTAssertEqual(found.first?.role, "AXButton")
        // The wide row aims at its word, not the middle of the row.
        XCTAssertEqual(found.first?.center, CGPoint(x: 80, y: 88))
        XCTAssertEqual(ScreenElementFinder.nearest(elements, to: "Crer").first, "Créer")
        // Reading order is a real order: low rows first, whatever the input order.
        let shuffled = [
            ScreenElement(role: "AXButton", label: "Low", frame: CGRect(x: 10, y: 380, width: 20, height: 10)),
            ScreenElement(role: "AXButton", label: "Top right", frame: CGRect(x: 300, y: 49, width: 20, height: 10)),
            ScreenElement(role: "AXButton", label: "Top left", frame: CGRect(x: 20, y: 51, width: 20, height: 10)),
            ScreenElement(role: "AXButton", label: "Middle", frame: CGRect(x: 600, y: 82, width: 20, height: 10)),
        ]
        XCTAssertEqual(ScreenElementFinder.controls(shuffled, visible: screen), ["Top left", "Top right", "Middle", "Low"])
        // Whatever the language, the buttons on screen are listed.
        XCTAssertEqual(ScreenElementFinder.controls(elements, visible: screen), ["Créer", "Créer un projet", "Recréer"])
    }

    func testLongWalksSpeedUpAndShortOnesKeepTheirSteps() {
        XCTAssertEqual(MascotDirector.walkRate(secondsAtNormalSpeed: 2), 1)
        XCTAssertEqual(MascotDirector.walkRate(secondsAtNormalSpeed: 8), 2)
        XCTAssertEqual(MascotDirector.walkRate(secondsAtNormalSpeed: 40), MascotDirector.maxWalkRate)
    }

    func testAWalkStopsOnTheNearestWholePass() {
        XCTAssertEqual(MascotDirector.passes(distance: 1000, perPass: 280), 4)
        XCTAssertEqual(MascotDirector.passes(distance: 100, perPass: 280), 1)
        XCTAssertEqual(MascotDirector.passes(distance: 700, perPass: 280), 3)
    }

    func testTheFingertipLandsOnTheTarget() {
        // A hand at 90% across, 40% down a 200 pt mascot, pointing at (1000, 500).
        let origin = MascotDirector.origin(placing: CGPoint(x: 0.9, y: 0.4), at: CGPoint(x: 1000, y: 500), side: 200)
        XCTAssertEqual(origin.x + 0.9 * 200, 1000, accuracy: 0.001)
        XCTAssertEqual(origin.y + (1 - 0.4) * 200, 500, accuracy: 0.001)
    }

    func testScreenshotPointsBecomeAppKitPoints() {
        XCTAssertEqual(MascotDirector.appKitPoint(fromTopLeft: CGPoint(x: 10, y: 100), mainScreenHeight: 900), CGPoint(x: 10, y: 800))
    }

    func testGlidesAreNeverJumpsNorCrawls() {
        XCTAssertEqual(MascotDirector.glideDuration(distance: 10), 0.3)
        XCTAssertEqual(MascotDirector.glideDuration(distance: 5000), 1.2)
    }

    // MARK: - Tools

    func testPlayMoveAndFindThroughTheLocalMCP() async throws {
        let host = FakeMaskoMCPHost()
        let toolbox = MaskoMCPToolbox(host: host)
        let playedRaw = await toolbox.call(name: "play", arguments: ["animation": "wave", "seconds": 2], clientName: nil)
        let played = try XCTUnwrap(playedRaw)
        XCTAssertFalse(played.isError)
        XCTAssertEqual(host.played.first?.animation, "wave")
        XCTAssertNil(host.played.first?.at)
        let unknownRaw = await toolbox.call(name: "play", arguments: ["animation": "dance"], clientName: nil)
        let unknown = try XCTUnwrap(unknownRaw)
        XCTAssertTrue(unknown.isError)
        XCTAssertTrue(unknown.text.contains("It has: wave"), unknown.text)

        let movedRaw = await toolbox.call(name: "move_to", arguments: ["x": 300, "y": 200], clientName: nil)
        let moved = try XCTUnwrap(movedRaw)
        XCTAssertFalse(moved.isError)
        XCTAssertEqual(host.movedTo, [CGPoint(x: 300, y: 200)])

        // An animation played on something found by its text.
        let onButtonRaw = await toolbox.call(name: "play", arguments: ["animation": "wave", "app": "Claude", "element": "creer", "say": "New chat here"], clientName: nil)
        let onButton = try XCTUnwrap(onButtonRaw)
        XCTAssertFalse(onButton.isError, onButton.text)
        XCTAssertEqual(host.played.last?.at, CGPoint(x: 60, y: 82))
        XCTAssertTrue(onButton.text.contains("right_hand"), onButton.text)

        let missingRaw = await toolbox.call(name: "play", arguments: ["animation": "wave", "element": "Crer"], clientName: nil)
        let missing = try XCTUnwrap(missingRaw)
        XCTAssertTrue(missing.isError)
        XCTAssertTrue(missing.text.contains("\"Créer\""), missing.text)

        let foundRaw = await toolbox.call(name: "find_on_screen", arguments: ["text": "Créer"], clientName: nil)
        let found = try XCTUnwrap(foundRaw)
        XCTAssertFalse(found.isError)
        XCTAssertTrue(found.text.contains("\"x\" : 60"), found.text)

        let nowhereRaw = await toolbox.call(name: "move_to", arguments: [:], clientName: nil)
        let nowhere = try XCTUnwrap(nowhereRaw)
        XCTAssertTrue(nowhere.isError)
    }
}
