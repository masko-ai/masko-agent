import MaskoPlayer
import XCTest
@testable import masko

/// The arbiter-to-player line: lasting values are `set`, one-offs are one
/// `fire` when their name turns on, on before off, and the names the player
/// computes are never sent.
@MainActor
final class MascotPlayerInputLineTests: XCTestCase {
    func testLastingValuesTurnOnBeforeOthersTurnOff() {
        let player = FakeMascotPlayer()
        let line = makeLine(player)

        line.apply([
            .init(name: "behavior::working", value: .bool(true), lifetime: .held),
            .init(name: "behavior::attention", value: .bool(false))
        ])
        line.apply([
            .init(name: "behavior::working", value: .bool(false)),
            .init(name: "behavior::attention", value: .bool(true), lifetime: .held)
        ])

        XCTAssertEqual(player.calls, [
            "set behavior::working true",
            // Needs you comes on before working goes off: no instant of rest.
            "set behavior::attention true",
            "set behavior::working false"
        ])
    }

    func testAValueAlreadyHeldOrNeverOnIsNotSentAgain() {
        let player = FakeMascotPlayer()
        let line = makeLine(player)

        line.apply([.init(name: "behavior::working", value: .bool(true), lifetime: .held)])
        line.apply([
            .init(name: "behavior::working", value: .bool(true), lifetime: .held),
            .init(name: "behavior::focus", value: .bool(false))
        ])

        XCTAssertEqual(player.calls, ["set behavior::working true"])
    }

    func testRestAndFrameMetadataAreNeverSent() {
        let player = FakeMascotPlayer()
        let line = makeLine(player)

        line.apply([
            .init(name: "behavior::rest", value: .bool(true)),
            .init(name: "behavior::hasActive", value: .bool(true)),
            .init(name: "behavior::exclusive", value: .bool(true)),
            .init(name: "behavior::priority", value: .number(64)),
            .init(name: "behavior::heldContact", value: .bool(true), lifetime: .held)
        ])

        XCTAssertEqual(player.calls, ["set behavior::heldContact true"])
    }

    func testOneOffFiresOnceWhileItsNameStaysOn() {
        let player = FakeMascotPlayer()
        let line = makeLine(player, started: true)
        let celebrate = MascotPlayerInputLine.Update(
            name: "behavior::celebrate",
            value: .bool(true),
            lifetime: .pulse,
            requestId: "agent-lifecycle:s1:celebrate"
        )

        line.apply([celebrate])
        line.apply([celebrate])
        line.apply([celebrate])

        XCTAssertEqual(player.calls, ["fire behavior::celebrate"])
    }

    func testAFiredNameIsNeverSetFalse() {
        let player = FakeMascotPlayer()
        let line = makeLine(player, started: true)

        line.apply([.init(name: "action::boop", value: .bool(true), lifetime: .pulse, requestId: "boop")])
        line.apply([.init(name: "action::boop", value: .bool(false), lifetime: .pulse, requestId: "boop")])

        // On a canvas trigger input, `set(false)` would cancel the boop.
        XCTAssertEqual(player.calls, ["fire action::boop"])
    }

    func testAReusedRequestIdFiresAgainOnceTheReactionIsDoneAndTheNameTurnsOnAgain() {
        let player = FakeMascotPlayer()
        let line = makeLine(player, started: true)
        let on = MascotPlayerInputLine.Update(
            name: "behavior::celebrate",
            value: .bool(true),
            lifetime: .pulse,
            requestId: "agent-lifecycle:s1:celebrate"
        )
        let off = MascotPlayerInputLine.Update(name: "behavior::celebrate", value: .bool(false))

        line.apply([on])
        XCTAssertEqual(line.reactionDone("behavior::celebrate"), ["agent-lifecycle:s1:celebrate"])
        line.apply([off])
        // The second turn of the same session uses the same request id.
        line.apply([on])

        XCTAssertEqual(player.calls, ["fire behavior::celebrate", "fire behavior::celebrate"])
    }

    func testANameThatTurnsOnAgainWhileItsFireIsPendingDoesNotFireAgain() {
        let player = FakeMascotPlayer()
        let line = makeLine(player, started: true)

        line.apply([.init(name: "behavior::celebrate", value: .bool(true), lifetime: .pulse, requestId: "a")])
        line.apply([.init(name: "behavior::celebrate", value: .bool(false))])
        line.apply([.init(name: "behavior::celebrate", value: .bool(true), lifetime: .pulse, requestId: "b")])

        XCTAssertEqual(player.calls, ["fire behavior::celebrate"])
        XCTAssertTrue(line.isPending(requestId: "a"))
        XCTAssertTrue(line.isPending(requestId: "b"))
        XCTAssertEqual(line.reactionDone("behavior::celebrate"), ["a", "b"])
        XCTAssertFalse(line.isPending(requestId: "a"))
    }

    func testFiresWaitForTheFirstFrameWhileLastingValuesChooseTheFirstPose() {
        let player = FakeMascotPlayer()
        let line = makeLine(player)

        line.apply([
            .init(name: "behavior::working", value: .bool(true), lifetime: .held),
            .init(name: "action::showcase", value: .bool(true), lifetime: .pulse, requestId: "showcase")
        ])
        XCTAssertEqual(player.calls, ["set behavior::working true"])
        XCTAssertTrue(line.isPending(requestId: "showcase"))

        line.firstFrameShown()

        XCTAssertEqual(player.calls, ["set behavior::working true", "fire action::showcase"])
    }

    func testFactsReachThePlayerOnlyWhenTheCanvasReadsThem() {
        let player = FakeMascotPlayer()
        let line = MascotPlayerInputLine(
            player: player,
            readNames: ["physics::hitLeft", "motion::tiltX"],
            speedInputs: []
        )

        line.setFact("motion::tiltX", .number(0.2))
        line.setFact("motion::tiltX", .number(0.4))
        line.setFact("motion::tiltY", .number(0.1))
        line.fireFact("physics::hitLeft")
        line.fireFact("physics::hitRight")
        XCTAssertEqual(player.calls, [])

        line.firstFrameShown()

        // Before the first frame only the latest tilt is kept.
        XCTAssertEqual(player.calls, ["set motion::tiltX 0.4", "fire physics::hitLeft"])
    }

    func testClickFiresOnlyWhenTheCanvasHasAClickedMove() {
        let reading = FakeMascotPlayer()
        let readingLine = MascotPlayerInputLine(player: reading, readNames: ["action::click"], speedInputs: [])
        readingLine.firstFrameShown()
        readingLine.click()
        readingLine.click()

        let silent = FakeMascotPlayer()
        let silentLine = MascotPlayerInputLine(player: silent, readNames: [], speedInputs: [])
        silentLine.firstFrameShown()
        silentLine.click()

        XCTAssertEqual(reading.calls, ["fire action::click"])
        XCTAssertEqual(silent.calls, [])
    }

    func testMusicTempoSetsTheCanvasSpeedInputs() {
        let player = FakeMascotPlayer()
        let line = MascotPlayerInputLine(player: player, readNames: [], speedInputs: ["music::tempo"])

        line.apply([.init(name: "behavior::rhythm", value: .bool(true), lifetime: .held)], speed: 1.5)
        line.apply([.init(name: "behavior::rhythm", value: .bool(true), lifetime: .held)], speed: 1.5)
        line.apply([.init(name: "behavior::rhythm", value: .bool(false))], speed: nil)

        XCTAssertEqual(player.calls, [
            "set behavior::rhythm true",
            "set music::tempo 1.5",
            "set behavior::rhythm false",
            "set music::tempo 1.0"
        ])
    }

    func testAbandonedFiresReturnEveryWaitingRequest() {
        let player = FakeMascotPlayer()
        let line = makeLine(player, started: true)
        line.apply([.init(name: "behavior::celebrate", value: .bool(true), lifetime: .pulse, requestId: "a")])
        line.apply([.init(name: "action::boop", value: .bool(true), lifetime: .pulse, requestId: "b")])

        XCTAssertEqual(line.abandonPendingFires(), ["a", "b"])
        XCTAssertFalse(line.isPending(requestId: "a"))
    }

    // MARK: - Instant starts

    /// Every routing the Mac's requests use. Only `.reflex` (the old
    /// engine's `.startTargetLoop`, straight into the pose) goes instant;
    /// the player starts the person stopping (letting go, the pointer
    /// leaving) at once by itself.
    func testOnlyTheReflexRequestsGoInstant() {
        let reflex = MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop)
        let responsivePath = MascotRoutingPolicy(delivery: .responsive, entry: .followPath)
        let responsiveEntry = MascotRoutingPolicy(delivery: .responsive, entry: .startEntryTransition)
        let callSites: [(String, MascotRoutingPolicy?, Bool)] = [
            ("MaskoCoreSystemApp hover behavior", responsivePath, false),
            ("MaskoCoreSystemApp hover action", responsivePath, false),
            ("MaskoCoreSystemApp grab", reflex, true),
            ("MaskoCoreSystemApp held shake", reflex, true),
            ("MaskoCoreSystemApp held contact after a shake", responsiveEntry, false),
            ("MaskoCoreSystemApp release rest", responsivePath, false),
            ("AgentLifecycleInput celebrate", reflex, true),
            ("AgentLifecycleInput error", reflex, true),
            ("AgentLifecycleInput working and the rest", .settledPath, false),
            ("AppRuntimeMascotControl speech with an error", reflex, true),
            ("AppRuntimeMascotControl speech with another behavior", .settledPath, false),
            ("AppRuntimeMascotControl behavior", .settledPath, false),
            ("A frame without routing metadata", nil, false)
        ]

        for (site, policy, instant) in callSites {
            XCTAssertEqual(MascotPlayerInputLine.isInstant(policy), instant, site)
        }
    }

    func testResponsiveAndSettledFramesGoWithoutInstant() {
        let player = FakeMascotPlayer()
        let line = makeLine(player, started: true)
        line.apply([.init(name: "behavior::heldContact", value: .bool(true), lifetime: .held)], instant: true)
        line.apply([
            .init(name: "behavior::heldShake", value: .bool(true), lifetime: .held),
            .init(name: "behavior::heldContact", value: .bool(false))
        ], instant: true)

        // The end of a shake goes back to held (responsive), then the
        // person lets go: rest, which the player computes (responsive).
        line.apply([
            .init(name: "behavior::heldContact", value: .bool(true), lifetime: .held),
            .init(name: "behavior::heldShake", value: .bool(false))
        ])
        line.apply([
            .init(name: "behavior::rest", value: .bool(true), lifetime: .held),
            .init(name: "behavior::heldContact", value: .bool(false))
        ])
        // Agent work (settled).
        line.apply([.init(name: "behavior::working", value: .bool(true), lifetime: .held)])

        XCTAssertEqual(player.calls, [
            "set behavior::heldContact true instant",
            "set behavior::heldShake true instant",
            "set behavior::heldContact false",
            "set behavior::heldContact true",
            "set behavior::heldShake false",
            "set behavior::heldContact false",
            "set behavior::working true"
        ])
    }

    func testValuesTurningOnInAReflexFrameGoInstant() {
        let player = FakeMascotPlayer()
        let line = makeLine(player, started: true)
        line.apply([.init(name: "behavior::working", value: .bool(true), lifetime: .held)])

        // A grab: held contact wins with reflex routing.
        line.apply([
            .init(name: "behavior::heldContact", value: .bool(true), lifetime: .held),
            .init(name: "behavior::working", value: .bool(false))
        ], instant: true)
        // Celebrate is a one-off with reflex routing.
        line.apply([
            .init(name: "behavior::celebrate", value: .bool(true), lifetime: .pulse, requestId: "c"),
            .init(name: "behavior::heldContact", value: .bool(false))
        ], instant: true)

        XCTAssertEqual(player.calls, [
            "set behavior::working true",
            "set behavior::heldContact true instant",
            // Values turning off never go instant.
            "set behavior::working false",
            "fire behavior::celebrate instant",
            "set behavior::heldContact false"
        ])
    }

    func testAValueAlreadyOnIsNotSentAgainByAReflexFrame() {
        let player = FakeMascotPlayer()
        let line = makeLine(player, started: true)

        line.apply([.init(name: "behavior::heldContact", value: .bool(true), lifetime: .held)])
        line.apply([.init(name: "behavior::heldContact", value: .bool(true), lifetime: .held)], instant: true)

        XCTAssertEqual(player.calls, ["set behavior::heldContact true"])
    }

    func testAReflexFireBeforeTheFirstFrameStaysInstant() {
        let player = FakeMascotPlayer()
        let line = makeLine(player)

        line.apply([.init(name: "action::boop", value: .bool(true), lifetime: .pulse, requestId: "b")], instant: true)
        XCTAssertEqual(player.calls, [])
        line.firstFrameShown()

        XCTAssertEqual(player.calls, ["fire action::boop instant"])
    }

    func testFactsNeverGoInstant() {
        let player = FakeMascotPlayer()
        let line = MascotPlayerInputLine(
            player: player,
            readNames: [
                "physics::grounded",
                "physics::hitGround",
                MascotPlayerInputNames.click
            ],
            speedInputs: []
        )
        line.firstFrameShown()

        line.setFact("physics::grounded", .bool(true))
        line.fireFact("physics::hitGround")
        line.click()

        XCTAssertEqual(player.calls, [
            "set physics::grounded true",
            "fire physics::hitGround",
            "fire action::click"
        ])
    }

    private func makeLine(_ player: FakeMascotPlayer, started: Bool = false) -> MascotPlayerInputLine {
        let line = MascotPlayerInputLine(player: player, readNames: [], speedInputs: [])
        if started {
            line.firstFrameShown()
        }
        return line
    }
}

/// A player that records the Mac's calls and lets a test send its events.
@MainActor
final class FakeMascotPlayer: MascotPlayerDriving {
    var onEvent: ((MaskoPlayer.Event) -> Void)?
    var sound = false
    private(set) var calls: [String] = []
    private(set) var updatedDeliveries: [Data] = []
    private(set) var isDestroyed = false

    func set(_ name: String, _ value: Bool, instant: Bool) {
        calls.append("set \(name) \(value)\(instant ? " instant" : "")")
    }

    func set(_ name: String, _ value: Double, instant: Bool) {
        calls.append("set \(name) \(value)\(instant ? " instant" : "")")
    }

    func fire(_ name: String, instant: Bool) {
        calls.append("fire \(name)\(instant ? " instant" : "")")
    }

    func updateDelivery(_ json: Data) -> Bool {
        updatedDeliveries.append(json)
        return true
    }

    func destroy() {
        isDestroyed = true
    }

    func emit(_ event: MaskoPlayer.Event) {
        onEvent?(event)
    }
}
