import Foundation
import XCTest
@testable import masko

@MainActor
final class PhysicsEngineClockTests: XCTestCase {
    func testStaticMascotSleepsAfterOneSettlementFrame() {
        let clock = ManualPhysicsFrameClock()
        let engine = PhysicsEngine(frameClock: clock)
        engine.configure(physics: nil, panelSize: 100)

        engine.start(at: CGPoint(x: 100, y: 100))

        XCTAssertTrue(clock.isRunning)
        XCTAssertEqual(engine.clockDiagnostics.activeReasons, [.settlement])

        clock.fire(dt: 1.0 / 60.0)

        XCTAssertFalse(clock.isRunning)
        XCTAssertEqual(engine.clockDiagnostics.frameCount, 1)
        XCTAssertEqual(engine.clockDiagnostics.startCount, 1)
        XCTAssertEqual(engine.clockDiagnostics.stopCount, 1)
        XCTAssertTrue(engine.clockDiagnostics.activeReasons.isEmpty)

        clock.fire(dt: 1.0 / 60.0)
        XCTAssertEqual(engine.clockDiagnostics.frameCount, 1)
    }

    func testGeometryChangesWakeExactlyOneSettlementFrame() {
        let clock = ManualPhysicsFrameClock()
        let engine = PhysicsEngine(frameClock: clock)
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 100, y: 100))
        clock.fire(dt: 1.0 / 60.0)
        XCTAssertFalse(clock.isRunning)

        engine.updatePanelSize(120)
        XCTAssertEqual(engine.clockDiagnostics.activeReasons, [.settlement])
        clock.fire(dt: 1.0 / 60.0)
        XCTAssertFalse(clock.isRunning)

        engine.updateMaskInsets(.zero)
        XCTAssertEqual(engine.clockDiagnostics.activeReasons, [.settlement])
        clock.fire(dt: 1.0 / 60.0)
        XCTAssertFalse(clock.isRunning)

        engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 800, height: 600))
        XCTAssertEqual(engine.clockDiagnostics.activeReasons, [.settlement])
        clock.fire(dt: 1.0 / 60.0)
        XCTAssertFalse(clock.isRunning)
    }

    func testCanvasMovementWakesAndClearingMovementSleeps() {
        let clock = ManualPhysicsFrameClock()
        let engine = PhysicsEngine(frameClock: clock)
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 100, y: 100))
        engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 1_000, height: 800))
        clock.fire(dt: 1.0 / 60.0)

        engine.setEdgeMovement(
            EdgeMovement(
                vx: 120,
                vy: nil,
                vxFrom: nil,
                vyFrom: nil,
                easing: nil,
                keyframes: nil
            ),
            duration: 1,
            isLoop: true
        )

        XCTAssertTrue(clock.isRunning)
        XCTAssertEqual(engine.clockDiagnostics.activeReasons, [.edgeMovement])
        clock.fire(dt: 0.05)
        XCTAssertEqual(engine.position.x, 106, accuracy: 0.001)

        engine.clearMovement()

        XCTAssertFalse(clock.isRunning)
    }

    func testVideoOnlyEdgeDoesNotWakeSleepingPhysics() {
        let clock = ManualPhysicsFrameClock()
        let engine = PhysicsEngine(frameClock: clock)
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 100, y: 100))
        clock.fire(dt: 1.0 / 60.0)
        XCTAssertFalse(clock.isRunning)

        engine.setEdgeMovement(nil, duration: 1, isLoop: true)

        XCTAssertFalse(clock.isRunning)
        XCTAssertTrue(engine.clockDiagnostics.activeReasons.isEmpty)
    }

    func testEasedVelocityUsesDeterministicEdgeTime() {
        let clock = ManualPhysicsFrameClock()
        var timestamp: CFTimeInterval = 10
        let engine = PhysicsEngine(frameClock: clock, now: { timestamp })
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 100, y: 100))
        engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 1_000, height: 800))
        clock.fire(dt: 1.0 / 60.0)
        engine.setEdgeMovement(
            EdgeMovement(
                vx: 100,
                vy: nil,
                vxFrom: 0,
                vyFrom: nil,
                easing: .preset("linear"),
                keyframes: nil
            ),
            duration: 1,
            isLoop: false
        )

        timestamp += 0.5
        clock.fire(dt: 0.05)

        XCTAssertEqual(engine.position.x, 102.5, accuracy: 0.01)
    }

    func testKeyframeMovementPreservesAuthoredPosition() {
        let clock = ManualPhysicsFrameClock()
        var timestamp: CFTimeInterval = 20
        let engine = PhysicsEngine(frameClock: clock, now: { timestamp })
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 100, y: 100))
        engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 1_000, height: 800))
        clock.fire(dt: 1.0 / 60.0)
        engine.setEdgeMovement(
            EdgeMovement(
                vx: nil,
                vy: nil,
                vxFrom: nil,
                vyFrom: nil,
                easing: nil,
                keyframes: [
                    MovementKeyframe(t: 0, x: 0, y: 0, smooth: false),
                    MovementKeyframe(t: 1, x: 1, y: -0.5, smooth: false)
                ]
            ),
            duration: 1,
            isLoop: false
        )

        timestamp += 0.5
        clock.fire(dt: 0.05)

        XCTAssertEqual(engine.position.x, 150, accuracy: 0.01)
        XCTAssertEqual(engine.position.y, 125, accuracy: 0.01)
        XCTAssertEqual(engine.clockDiagnostics.activeReasons, [.edgeMovement])
    }

    func testWallCollisionAndBlockedFireOnceDuringContinuousMovement() {
        let clock = ManualPhysicsFrameClock()
        let engine = PhysicsEngine(frameClock: clock)
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 90, y: 100))
        engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 200, height: 800))
        engine.updateMaskInsets(.zero)
        clock.fire(dt: 1.0 / 60.0)
        var collisions: [String] = []
        engine.onCollision = { collisions.append($0) }
        engine.setEdgeMovement(
            EdgeMovement(
                vx: 1_000,
                vy: nil,
                vxFrom: nil,
                vyFrom: nil,
                easing: nil,
                keyframes: nil
            ),
            duration: 1,
            isLoop: true
        )

        clock.fire(dt: 0.02)
        clock.fire(dt: 0.02)

        XCTAssertEqual(engine.position.x, 100, accuracy: 0.001)
        XCTAssertEqual(collisions.filter { $0 == "hitRight" }.count, 1)
        XCTAssertEqual(collisions.filter { $0 == "blocked" }.count, 1)
    }

    func testLargeResumeDeltaIsIgnoredBeforeNormalFramesContinue() {
        let clock = ManualPhysicsFrameClock()
        let engine = PhysicsEngine(frameClock: clock)
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 100, y: 100))
        engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 1_000, height: 800))
        clock.fire(dt: 1.0 / 60.0)
        engine.setEdgeMovement(
            EdgeMovement(
                vx: 100,
                vy: nil,
                vxFrom: nil,
                vyFrom: nil,
                easing: nil,
                keyframes: nil
            ),
            duration: 1,
            isLoop: true
        )

        clock.fire(dt: 5)
        XCTAssertEqual(engine.position.x, 100, accuracy: 0.001)
        XCTAssertTrue(clock.isRunning)

        clock.fire(dt: 0.05)
        XCTAssertEqual(engine.position.x, 105, accuracy: 0.001)
    }

    func testDragPausesClockWithoutLosingActiveCanvasMovement() {
        let clock = ManualPhysicsFrameClock()
        let engine = PhysicsEngine(frameClock: clock)
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 100, y: 100))
        clock.fire(dt: 1.0 / 60.0)
        engine.setEdgeMovement(
            EdgeMovement(
                vx: 80,
                vy: nil,
                vxFrom: nil,
                vyFrom: nil,
                easing: nil,
                keyframes: nil
            ),
            duration: 1,
            isLoop: true
        )
        XCTAssertTrue(clock.isRunning)

        engine.beginDrag()
        XCTAssertFalse(clock.isRunning)

        engine.endDrag(at: CGPoint(x: 220, y: 180))
        XCTAssertTrue(clock.isRunning)
        XCTAssertTrue(engine.clockDiagnostics.activeReasons.contains(.edgeMovement))
        XCTAssertTrue(engine.clockDiagnostics.activeReasons.contains(.settlement))
    }

    func testAnimatedPlacementWakesAClockThatWasSleeping() {
        let clock = ManualPhysicsFrameClock()
        var timestamp: CFTimeInterval = 100
        let engine = PhysicsEngine(frameClock: clock, now: { timestamp })
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 100, y: 100))
        engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 1_000, height: 800))
        clock.fire(dt: 1.0 / 60.0)
        XCTAssertFalse(clock.isRunning)

        engine.place(at: CGPoint(x: 300, y: 200), animated: true)
        XCTAssertTrue(clock.isRunning)
        XCTAssertTrue(engine.clockDiagnostics.activeReasons.contains(.placementAnimation))

        timestamp += 0.125
        clock.fire(dt: 0.05)
        XCTAssertGreaterThan(engine.position.x, 100)
        XCTAssertLessThan(engine.position.x, 300)

        timestamp += 0.125
        clock.fire(dt: 0.05)
        XCTAssertEqual(engine.position, CGPoint(x: 300, y: 200))
        XCTAssertFalse(clock.isRunning)
    }

    func testGravityKeepsClockAwakeUntilCollisionGroundsMascot() {
        let clock = ManualPhysicsFrameClock()
        let engine = PhysicsEngine(frameClock: clock)
        engine.configure(
            physics: PhysicsConfig(gravity: 1_000, bounce: 0, motion: nil),
            panelSize: 100
        )
        engine.start(at: CGPoint(x: 100, y: 40))
        engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 1_000, height: 800))

        XCTAssertTrue(engine.clockDiagnostics.activeReasons.contains(.gravity))
        for _ in 0..<20 where clock.isRunning {
            clock.fire(dt: 0.05)
        }

        XCTAssertTrue(engine.isGrounded)
        XCTAssertFalse(clock.isRunning)
        XCTAssertEqual(engine.position.y, 0, accuracy: 0.001)
    }

    func testReleaseGlideWakesAfterDragAndSleepsWhenItFinishes() {
        let clock = ManualPhysicsFrameClock()
        let engine = PhysicsEngine(frameClock: clock)
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 100, y: 100))
        engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 1_000, height: 800))
        clock.fire(dt: 1.0 / 60.0)
        XCTAssertFalse(clock.isRunning)

        engine.beginDrag()
        engine.endDrag(
            at: CGPoint(x: 100, y: 100),
            releaseIntent: .flick(direction: CGVector(dx: 1, dy: 0), strength: 1)
        )

        XCTAssertTrue(clock.isRunning)
        XCTAssertTrue(engine.clockDiagnostics.activeReasons.contains(.releaseGlide))
        for _ in 0..<4 where clock.isRunning {
            clock.fire(dt: 0.05)
        }

        XCTAssertEqual(engine.position.x, 188, accuracy: 0.001)
        XCTAssertFalse(clock.isRunning)
    }

    func testStopIsTerminalAndInvalidatesLateClockCallbacks() {
        let clock = ManualPhysicsFrameClock()
        let engine = PhysicsEngine(frameClock: clock)
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 100, y: 100))

        engine.stop()

        XCTAssertTrue(clock.isInvalidated)
        XCTAssertFalse(clock.isRunning)
        let framesAtStop = engine.clockDiagnostics.frameCount
        clock.fire(dt: 1.0 / 60.0)
        engine.start(at: CGPoint(x: 200, y: 200))
        XCTAssertFalse(clock.isRunning)
        XCTAssertEqual(engine.clockDiagnostics.frameCount, framesAtStop)
    }

    func testClockTransitionsEmitOnlyBoundedDeveloperTimelineEvents() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("physics-clock-timeline-\(UUID().uuidString)", isDirectory: true)
        let file = directory.appendingPathComponent("timeline.jsonl")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: directory,
            fileURL: file
        ))
        let clock = ManualPhysicsFrameClock()

        MaskoDeveloperTimeline.withWriter(timeline) {
            let engine = PhysicsEngine(frameClock: clock)
            engine.configure(physics: nil, panelSize: 100)
            engine.start(at: CGPoint(x: 100, y: 100))
            clock.fire(dt: 1.0 / 60.0)
        }
        timeline.flush()

        let data = try Data(contentsOf: file)
        let names = try String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .compactMap { line -> String? in
                let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                let details = row?["details"] as? [String: Any]
                return details?["name"] as? String
            }
            .filter { $0.hasPrefix("frame_clock_") }

        XCTAssertEqual(names, ["frame_clock_started", "frame_clock_stopped"])
    }
}

@MainActor
private final class ManualPhysicsFrameClock: PhysicsFrameClock {
    var onFrame: ((TimeInterval) -> Void)?
    private(set) var isRunning = false
    private(set) var isInvalidated = false

    func start() {
        guard !isInvalidated else { return }
        isRunning = true
    }

    func stop() {
        isRunning = false
    }

    func invalidate() {
        isRunning = false
        isInvalidated = true
        onFrame = nil
    }

    func fire(dt: TimeInterval) {
        guard isRunning else { return }
        onFrame?(dt)
    }
}
