import MaskoPlayer
import XCTest
@testable import masko

/// The player's runtime: events reach physics, masks, the app and the
/// launcher; a refused delivery is reported before anything shows.
@MainActor
final class MascotPlayerRuntimeTests: XCTestCase {
    func testFirstClipShowsThePlayerAndSendsTheFiresThatWaited() {
        let fixture = makeRuntime()
        var outcomes: [MascotPlayerRuntime.StartOutcome] = []
        fixture.runtime.onStartOutcome = { outcomes.append($0) }

        fixture.runtime.setResolvedInputs(
            [
                MascotOverlayInputUpdate(name: "behavior::working", value: .bool(true), lifetime: .held),
                MascotOverlayInputUpdate(name: "behavior::celebrate", value: .bool(true), lifetime: .pulse, requestId: "done")
            ],
            evaluationInputName: "behavior::celebrate",
            loopExitMode: .afterLoop,
            routingPolicy: nil,
            payload: nil,
            options: MascotOverlayInputOptions()
        )
        XCTAssertEqual(fixture.player.calls, [
            "set physics::isGrounded true",
            "set behavior::working true"
        ])

        fixture.player.emit(.clip(clip: "idle-loop", kind: .pose, rate: 1))
        fixture.player.emit(.clip(clip: "idle-loop", kind: .pose, rate: 1))

        XCTAssertEqual(outcomes, [.shown])
        XCTAssertEqual(fixture.presenter.log, ["present Walker", "promote"])
        XCTAssertEqual(fixture.player.calls.last, "fire behavior::celebrate")
        XCTAssertTrue(fixture.runtime.isFirstFrameShown)
        XCTAssertTrue(fixture.player.sound, "talking clips speak on the desk")
    }

    func testARefusedDeliveryIsReportedBeforeAnythingShows() {
        let fixture = makeRuntime()
        var outcomes: [MascotPlayerRuntime.StartOutcome] = []
        fixture.runtime.onStartOutcome = { outcomes.append($0) }

        fixture.player.emit(.error(code: "invalid_graph", detail: "edge walk isLoop disagrees"))

        XCTAssertEqual(outcomes, [.refused(code: "invalid_graph", detail: "edge walk isLoop disagrees")])
        XCTAssertTrue(fixture.runtime.isFailedStart)
    }

    func testAClipErrorIsNotARefusal() {
        let fixture = makeRuntime()
        var outcomes: [MascotPlayerRuntime.StartOutcome] = []
        fixture.runtime.onStartOutcome = { outcomes.append($0) }

        fixture.player.emit(.error(code: "clip_failed", detail: "idle-loop"))
        fixture.player.emit(.clip(clip: "still:idle", kind: .still, rate: 1))

        XCTAssertEqual(outcomes, [.shown])
        XCTAssertFalse(fixture.runtime.isFailedStart)
        XCTAssertEqual(fixture.runtime.debugLastResult, "clip_failed idle-loop")
    }

    func testMovesAndWalkingLoopsMoveTheWindowWhenTheirClipShows() {
        let fixture = makeRuntime()

        fixture.player.emit(.clip(clip: "idle-loop", kind: .pose, rate: 1))
        fixture.player.emit(.clip(clip: "to-walk", kind: .move, rate: 1))
        fixture.player.emit(.movement(edge: "to-walk", movement: .null, rate: 1, seconds: 1.5))
        fixture.player.emit(.pose(pose: "walk"))
        fixture.player.emit(.clip(clip: "walk-loop", kind: .pose, rate: 1))
        // The same loop again: `.clip` repeats on every loop.
        fixture.player.emit(.clip(clip: "walk-loop", kind: .pose, rate: 1))
        fixture.player.emit(.clip(clip: "to-idle", kind: .move, rate: 1))
        fixture.player.emit(.pose(pose: "idle"))
        fixture.player.emit(.clip(clip: "still:idle", kind: .still, rate: 1))

        XCTAssertEqual(fixture.physics.movements, [
            "none 2.0 loop",       // idle loop, no movement
            "move 1.5",            // the walk's slide, over the clip's seconds
            "none 0.0",            // pose entered: the slide stops
            "walk 4.0 loop",       // the walking loop carries the window
            "none 0.0",            // a move without movement stops it
            "none 0.0",            // pose entered
            "none 0.0"             // a still never moves
        ])
        XCTAssertEqual(fixture.physics.invalidations, 5)
        XCTAssertEqual(fixture.masks.last, .some(nil), "a still makes the whole square clickable")
    }

    func testReactionDoneEndsTheRequestsThatAskedForIt() {
        let fixture = makeRuntime()
        var finished: [Set<String>] = []
        fixture.runtime.onReactionFinished = { finished.append($0) }
        fixture.player.emit(.clip(clip: "idle-loop", kind: .pose, rate: 1))

        fixture.runtime.setResolvedInputs(
            [MascotOverlayInputUpdate(name: "behavior::celebrate", value: .bool(true))],
            evaluationInputName: "behavior::celebrate",
            loopExitMode: .afterLoop,
            routingPolicy: nil,
            payload: nil,
            options: MascotOverlayInputOptions(
                inputLifetime: .pulse,
                origin: MascotInputOrigin(requestId: "agent-lifecycle:s1:celebrate", appId: "claude-code")
            )
        )
        XCTAssertTrue(fixture.runtime.isReactionPending(requestId: "agent-lifecycle:s1:celebrate"))

        fixture.player.emit(.reactionDone(name: "behavior::celebrate", used: true))

        XCTAssertEqual(finished, [["agent-lifecycle:s1:celebrate"]])
        XCTAssertFalse(fixture.runtime.isReactionPending(requestId: "agent-lifecycle:s1:celebrate"))
    }

    func testOnlyAReflexFrameStartsItsPoseInstantly() {
        let fixture = makeRuntime()
        fixture.player.emit(.clip(clip: "idle-loop", kind: .pose, rate: 1))

        fixture.runtime.setResolvedInputs(
            [MascotOverlayInputUpdate(name: "behavior::working", value: .bool(true), lifetime: .held)],
            evaluationInputName: "behavior::working",
            loopExitMode: .afterLoop,
            routingPolicy: .settledPath,
            payload: nil,
            options: MascotOverlayInputOptions()
        )
        fixture.runtime.setResolvedInputs(
            [
                MascotOverlayInputUpdate(name: "behavior::heldContact", value: .bool(true), lifetime: .held),
                MascotOverlayInputUpdate(name: "behavior::working", value: .bool(false))
            ],
            evaluationInputName: "behavior::heldContact",
            loopExitMode: .immediate,
            routingPolicy: MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop),
            payload: nil,
            options: MascotOverlayInputOptions()
        )
        fixture.runtime.setResolvedInputs(
            [
                MascotOverlayInputUpdate(name: "behavior::heldContact", value: .bool(false)),
                MascotOverlayInputUpdate(name: "behavior::working", value: .bool(true), lifetime: .held)
            ],
            evaluationInputName: "behavior::working",
            loopExitMode: .immediate,
            routingPolicy: .responsivePath,
            payload: nil,
            options: MascotOverlayInputOptions()
        )

        XCTAssertEqual(Array(fixture.player.calls.suffix(5)), [
            "set behavior::working true",
            "set behavior::heldContact true instant",
            "set behavior::working false",
            "set behavior::working true",
            "set behavior::heldContact false"
        ])
    }

    func testPhysicsHitsFireAndGroundIsSet() {
        let fixture = makeRuntime()
        fixture.player.emit(.clip(clip: "idle-loop", kind: .pose, rate: 1))

        fixture.runtime.physicsCollision("hitLeft")
        fixture.runtime.physicsCollision("hitTop")
        fixture.runtime.physicsCollision("isGrounded:false")

        // `hitTop` is not read by the canvas.
        XCTAssertEqual(Array(fixture.player.calls.suffix(2)), [
            "fire physics::hitLeft",
            "set physics::isGrounded false"
        ])
    }

    func testTearDownRetiresThePlayerAndEndsItsWaitingRequests() {
        let fixture = makeRuntime()
        var finished: [Set<String>] = []
        fixture.runtime.onReactionFinished = { finished.append($0) }
        fixture.runtime.setResolvedInputs(
            [MascotOverlayInputUpdate(name: "action::boop", value: .bool(true), lifetime: .pulse, requestId: "boop")],
            evaluationInputName: "action::boop",
            loopExitMode: .afterLoop,
            routingPolicy: nil,
            payload: nil,
            options: MascotOverlayInputOptions()
        )

        fixture.runtime.tearDown()
        fixture.player.emit(.clip(clip: "idle-loop", kind: .pose, rate: 1))

        XCTAssertEqual(fixture.presenter.log, ["present Walker", "retire"])
        XCTAssertEqual(finished, [["boop"]])
        XCTAssertFalse(fixture.runtime.isFirstFrameShown, "a torn-down runtime ignores its player")
    }

    func testANewPlayerGetsTheHeldValuesOfTheMoment() {
        let fixture = makeRuntime()
        let coordinator = MascotOverlayRuntimeControlCoordinator(
            runtime: { nil },
            config: { nil },
            isAnySessionWorking: { false },
            updateAutoHide: { _ in }
        )
        coordinator.setMascotInputs(
            [
                MascotOverlayInputUpdate(name: "behavior::working", value: .bool(true)),
                MascotOverlayInputUpdate(name: "behavior::rest", value: .bool(false)),
                MascotOverlayInputUpdate(name: "action::boop", value: .bool(true), lifetime: .pulse)
            ],
            evaluationInputName: "behavior::working",
            loopExitMode: .afterLoop,
            routingPolicy: nil,
            payload: nil,
            options: MascotOverlayInputOptions(inputLifetime: .held)
        )

        coordinator.runtimeDidAttach(fixture.runtime)

        // Held values only: a one-off is not a start value.
        XCTAssertEqual(fixture.player.calls, [
            "set physics::isGrounded true",
            "set behavior::working true"
        ])
    }

    func testSameReleaseKeepsPlayingWithNewLinksOnly() throws {
        let fixture = makeRuntime()
        var refreshed = try XCTUnwrap(MascotDeliveryDocument(data: Data(Self.delivery(linkVersion: "v2").utf8)))
        refreshed.applyMacUpgrades()
        let candidate = MascotPlayableDelivery(
            config: fixture.runtime.prepared.config,
            document: refreshed,
            source: nil,
            mascotKey: fixture.runtime.prepared.mascotKey
        ).prepared(cache: fixture.cache)

        XCTAssertTrue(fixture.runtime.prepared.isSameRelease(as: candidate))
        fixture.runtime.adoptLinks(of: candidate)

        // The cache paths do not change with a signed link's query.
        XCTAssertEqual(fixture.player.updatedDeliveries.count, 0)
    }

    // MARK: - Fixture

    private struct Fixture {
        let runtime: MascotPlayerRuntime
        let player: FakeMascotPlayer
        let presenter: FakePresenter
        let physics: FakePhysics
        let masks: MaskRecorder
        let cache: VideoCache
    }

    private func makeRuntime() -> Fixture {
        let cache = VideoCache(
            cacheDir: FileManager.default.temporaryDirectory.appendingPathComponent("player-runtime-\(UUID().uuidString)"),
            downloader: NoDownloads(),
            validateVideo: { _ in true }
        )
        var document = MascotDeliveryDocument(data: Data(Self.delivery(linkVersion: "v1").utf8))!
        document.applyMacUpgrades()
        let config = try! JSONDecoder().decode(
            DeliveryEnvelope.self,
            from: Data(Self.delivery(linkVersion: "v1").utf8)
        ).runtimeGraph.toAnimationConfig()
        let prepared = MascotPlayableDelivery(
            config: config,
            document: document,
            source: nil,
            mascotKey: "config:Walker"
        ).prepared(cache: cache)
        let player = FakeMascotPlayer()
        let presenter = FakePresenter()
        let runtime = MascotPlayerRuntime(
            prepared: prepared,
            presenter: presenter,
            bus: nil,
            cache: cache,
            makePlayer: { _, _ in player }
        )
        let physics = FakePhysics()
        runtime.physics = physics
        let masks = MaskRecorder()
        runtime.onMaskInsetsChanged = { masks.append($0) }
        return Fixture(runtime: runtime, player: player, presenter: presenter, physics: physics, masks: masks, cache: cache)
    }

    private struct DeliveryEnvelope: Decodable {
        let runtimeGraph: MascotRuntimeGraph
    }

    static func delivery(linkVersion: String) -> String {
        """
        {
          "deliverySchemaVersion": 1,
          "playerContract": 1,
          "requires": [],
          "target": "macos",
          "mode": "selected",
          "release": {"id": "rel-1"},
          "runtimeGraph": {
            "runtimeGraphSchemaVersion": 1,
            "version": "1.0",
            "name": "Walker",
            "initialNode": "idle",
            "autoPlay": true,
            "nodes": [
              {"id": "idle", "name": "Idle", "transparentThumbnailUrl": "https://cdn.test/idle.png?sig=\(linkVersion)"},
              {"id": "walk", "name": "Walk"}
            ],
            "inputs": [],
            "edges": [
              {"id": "idle-loop", "source": "idle", "target": "idle", "isLoop": true, "duration": 2,
               "videos": {"hevc": "https://cdn.test/idle-loop.mov?sig=\(linkVersion)"}},
              {"id": "walk-loop", "source": "walk", "target": "walk", "isLoop": true, "duration": 4,
               "videos": {"hevc": "https://cdn.test/walk-loop.mov?sig=\(linkVersion)"},
               "movement": {"vx": 0.5}},
              {"id": "to-walk", "source": "idle", "target": "walk", "isLoop": false, "duration": 1.5,
               "conditions": [{"input": "physics::hitLeft"}],
               "videos": {"hevc": "https://cdn.test/to-walk.mov?sig=\(linkVersion)"},
               "movement": {"vx": 1}},
              {"id": "to-idle", "source": "walk", "target": "idle", "isLoop": false, "duration": 1,
               "conditions": [{"input": "physics::isGrounded", "value": false}],
               "videos": {"hevc": "https://cdn.test/to-idle.mov?sig=\(linkVersion)"}}
            ]
          }
        }
        """
    }
}

@MainActor
private final class FakePresenter: MascotPlayerPresenting {
    private(set) var log: [String] = []

    func present(_ player: any MascotPlayerDriving, accessibilityName: String) {
        log.append("present \(accessibilityName)")
    }

    func promote(_ player: any MascotPlayerDriving) {
        log.append("promote")
    }

    func retire(_ player: any MascotPlayerDriving) {
        log.append("retire")
    }
}

@MainActor
private final class FakePhysics: MascotPlayerPhysics {
    private(set) var movements: [String] = []
    private(set) var invalidations = 0

    func setEdgeMovement(_ movement: EdgeMovement?, duration: Double, isLoop: Bool) {
        let name: String
        if let movement {
            name = movement.vx == 0.5 ? "walk" : "move"
        } else {
            name = "none"
        }
        movements.append("\(name) \(duration)\(isLoop ? " loop" : "")")
    }

    func invalidateMaskInsets() {
        invalidations += 1
    }

    func updateMaskInsets(_ normalized: NormalizedMaskInsets) {}
}

@MainActor
private final class MaskRecorder {
    private(set) var regions: [MascotPanelHitTestRegion?] = []
    var last: MascotPanelHitTestRegion?? { regions.last }

    func append(_ region: MascotPanelHitTestRegion?) {
        regions.append(region)
    }
}

private struct NoDownloads: VideoDownloading {
    func download(
        from url: URL,
        to stagingURL: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> VideoDownloadResponse {
        throw URLError(.notConnectedToInternet)
    }
}
