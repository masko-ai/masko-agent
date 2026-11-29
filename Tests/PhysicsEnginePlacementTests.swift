import CoreGraphics
import XCTest
@testable import masko

@MainActor
final class PhysicsEnginePlacementTests: XCTestCase {
    func testPlaceUpdatesPositionThroughPositionCallback() {
        let engine = PhysicsEngine()
        var positions: [CGPoint] = []
        engine.onPositionChanged = { positions.append($0) }

        engine.place(at: CGPoint(x: 40, y: 80), animated: false)

        XCTAssertEqual(engine.position, CGPoint(x: 40, y: 80))
        XCTAssertEqual(positions, [CGPoint(x: 40, y: 80)])
    }

    func testReleaseFlickGlidesByBoundedDistanceBeforeCanvasMovementResumes() {
        let engine = PhysicsEngine()
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 100, y: 100))
        engine.stop()
        engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 1000, height: 800))
        engine.setEdgeMovement(
            EdgeMovement(
                vx: 1000,
                vy: nil,
                vxFrom: nil,
                vyFrom: nil,
                easing: nil,
                keyframes: nil
            ),
            duration: 1,
            isLoop: true
        )

        engine.beginDrag()
        engine.endDrag(
            at: CGPoint(x: 100, y: 100),
            releaseIntent: .flick(direction: CGVector(dx: 1, dy: 0), strength: 1)
        )
        engine.stepForTesting(dt: 0.05)

        XCTAssertGreaterThan(engine.position.x, 100)
        XCTAssertLessThan(engine.position.x, 181)

        for _ in 0..<3 {
            engine.stepForTesting(dt: 0.05)
        }
        XCTAssertEqual(engine.position.x, 188, accuracy: 0.001)
        engine.stop()
    }

    func testPlaceReleaseDoesNotGlide() {
        let engine = PhysicsEngine()
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 100, y: 100))
        engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 1000, height: 800))

        engine.beginDrag()
        engine.endDrag(at: CGPoint(x: 100, y: 100), releaseIntent: .place)
        engine.stepForTesting(dt: 0.05)

        engine.stop()
        XCTAssertEqual(engine.position.x, 100, accuracy: 0.001)
        XCTAssertEqual(engine.position.y, 100, accuracy: 0.001)
    }

    func testReleaseFlickTargetRespectsScreenBounds() {
        let engine = PhysicsEngine()
        engine.configure(physics: nil, panelSize: 100)
        engine.start(at: CGPoint(x: 890, y: 100))
        engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 1000, height: 800))

        engine.beginDrag()
        engine.endDrag(
            at: CGPoint(x: 900, y: 100),
            releaseIntent: .flick(direction: CGVector(dx: 1, dy: 0), strength: 1)
        )
        engine.stepForTesting(dt: 0.3)

        engine.stop()
        XCTAssertEqual(engine.position.x, 900, accuracy: 0.001)
    }
}
