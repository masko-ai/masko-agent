import CoreGraphics
import XCTest
@testable import masko

@MainActor
final class MascotInteractionObserverVelocityTests: XCTestCase {
    func testHoverMustDwellBeforeEmittingRawHover() async throws {
        let observer = MascotInteractionObserver()
        observer.hoverContextProvider = {
            MascotHoverContext(isInsideInteractiveRegion: true, diagnostics: [:])
        }
        var emitted: [(String, ConditionValue)] = []
        observer.onInputChanged = { name, value in emitted.append((name, value)) }

        observer.hoverChanged(true)

        XCTAssertFalse(emitted.contains { $0.0 == MascotRawInput.Interactive.hovering })

        try await Task.sleep(nanoseconds: 220_000_000)

        XCTAssertEqual(emitted.map(\.0), [MascotRawInput.Interactive.hovering])
        XCTAssertEqual(emitted.first?.1.boolValue, true)
    }

    func testShortHoverCandidateIsCanceledBeforeDwell() async throws {
        let observer = MascotInteractionObserver()
        observer.hoverContextProvider = {
            MascotHoverContext(isInsideInteractiveRegion: true, diagnostics: [:])
        }
        var emitted: [(String, ConditionValue)] = []
        observer.onInputChanged = { name, value in emitted.append((name, value)) }

        observer.hoverChanged(true)
        observer.hoverChanged(false)

        try await Task.sleep(nanoseconds: 220_000_000)

        XCTAssertTrue(emitted.isEmpty)
    }

    func testHoverOutsideInteractiveRegionIsIgnored() async throws {
        let observer = MascotInteractionObserver()
        observer.hoverContextProvider = {
            MascotHoverContext(isInsideInteractiveRegion: false, diagnostics: [:])
        }
        var emitted: [(String, ConditionValue)] = []
        observer.onInputChanged = { name, value in emitted.append((name, value)) }

        observer.hoverChanged(true)

        try await Task.sleep(nanoseconds: 220_000_000)

        XCTAssertTrue(emitted.isEmpty)
    }

    func testActiveHoverEndsImmediately() async throws {
        let observer = MascotInteractionObserver()
        observer.hoverContextProvider = {
            MascotHoverContext(isInsideInteractiveRegion: true, diagnostics: [:])
        }
        var emitted: [(String, ConditionValue)] = []
        observer.onInputChanged = { name, value in emitted.append((name, value)) }

        observer.hoverChanged(true)
        try await Task.sleep(nanoseconds: 220_000_000)
        observer.hoverChanged(false)

        XCTAssertEqual(emitted.map(\.0), [
            MascotRawInput.Interactive.hovering,
            MascotRawInput.Interactive.hovering,
            MascotRawInput.Interactive.hoverEnd,
        ])
        XCTAssertEqual(emitted[0].1.boolValue, true)
        XCTAssertEqual(emitted[1].1.boolValue, false)
        XCTAssertEqual(emitted[2].1.boolValue, true)
    }

    func testDragBeganAndEndedEmitGrabbingState() {
        let observer = MascotInteractionObserver()
        var emitted: [(String, ConditionValue)] = []
        observer.onInputChanged = { name, value in emitted.append((name, value)) }

        XCTAssertFalse(observer.isGrabVisualActive)

        observer.dragBegan()
        XCTAssertTrue(observer.isGrabVisualActive)

        _ = observer.dragEnded(at: CGPoint(x: 0, y: 0))
        XCTAssertFalse(observer.isGrabVisualActive)

        XCTAssertEqual(emitted.map(\.0), [
            MascotRawInput.Interactive.grabbing,
            MascotRawInput.Interactive.grabbing,
        ])
        XCTAssertEqual(emitted.map { $0.1.boolValue }, [true, false])
    }

    func testMouseUpAfterPickupEmitsDroppedAndEndsGrab() {
        let observer = MascotInteractionObserver()
        observer.seedActivePickedUpDragForTesting(samples: [
            (CGPoint(x: 0, y: 0), 0.00),
            (CGPoint(x: 24, y: 0), 0.12),
            (CGPoint(x: 40, y: 0), 0.24),
        ])
        var emitted: [(String, ConditionValue)] = []
        observer.onInputChanged = { name, value in emitted.append((name, value)) }

        _ = observer.dragEnded(at: CGPoint(x: 42, y: 0))

        XCTAssertTrue(emitted.contains { $0.0 == MascotRawInput.Interactive.dropped && $0.1.boolValue })
        XCTAssertTrue(emitted.contains { $0.0 == MascotRawInput.Interactive.grabbing && !$0.1.boolValue })
        XCTAssertFalse(observer.isGrabVisualActive)
    }

    func testNewDragCleanupDoesNotEmitReleaseTrigger() {
        let observer = MascotInteractionObserver()
        observer.seedActivePickedUpDragForTesting(samples: [
            (CGPoint(x: 0, y: 0), 0.00),
            (CGPoint(x: 36, y: 0), 0.12),
            (CGPoint(x: 72, y: 0), 0.24),
        ])
        var emitted: [(String, ConditionValue)] = []
        observer.onInputChanged = { name, value in emitted.append((name, value)) }

        observer.dragBegan()

        XCTAssertFalse(emitted.contains { $0.0 == MascotRawInput.Interactive.dropped })
        XCTAssertFalse(emitted.contains { $0.0 == MascotRawInput.Interactive.flung })
        XCTAssertFalse(emitted.contains { $0.0 == MascotRawInput.Interactive.grabbing && !$0.1.boolValue })
        XCTAssertTrue(observer.isGrabVisualActive)
    }

    func testFastAlternatingHeldMovementCreatesShakeSignal() {
        let observer = MascotInteractionObserver()

        let signal = observer.heldShakeSignalForTesting(samples: [
            (CGPoint(x: 0, y: 0), 0.00),
            (CGPoint(x: 36, y: 0), 0.08),
            (CGPoint(x: -34, y: 0), 0.16),
            (CGPoint(x: 38, y: 0), 0.24),
            (CGPoint(x: -32, y: 0), 0.32),
        ])

        XCTAssertNotNil(signal)
        XCTAssertGreaterThanOrEqual(signal?.reversals ?? 0, 2)
        XCTAssertGreaterThan(signal?.travel ?? 0, 48)
        XCTAssertGreaterThan(signal?.speed ?? 0, 360)
    }

    func testSlowOneDirectionHeldMovementDoesNotCreateShakeSignal() {
        let observer = MascotInteractionObserver()

        let signal = observer.heldShakeSignalForTesting(samples: [
            (CGPoint(x: 0, y: 0), 0.00),
            (CGPoint(x: 12, y: 0), 0.25),
            (CGPoint(x: 24, y: 0), 0.50),
            (CGPoint(x: 36, y: 0), 0.75),
            (CGPoint(x: 48, y: 0), 1.00),
        ])

        XCTAssertNil(signal)
    }

    func testReleaseVelocityUsesLatestMeaningfulDirectionAfterDirectionChange() {
        let observer = MascotInteractionObserver()

        let velocity = observer.releaseVelocityForTesting(samples: [
            (CGPoint(x: 0, y: 0), 0.00),
            (CGPoint(x: 200, y: 0), 0.08),
            (CGPoint(x: 190, y: 0), 0.10),
            (CGPoint(x: 180, y: 0), 0.12),
            (CGPoint(x: 170, y: 0), 0.14),
            (CGPoint(x: 160, y: 0), 0.16),
        ])

        XCTAssertLessThan(velocity.dx, 0)
        XCTAssertEqual(velocity.dy, 0, accuracy: 0.001)
        XCTAssertGreaterThan(velocity.magnitude, 400)
    }

    func testReleaseVelocityKeepsRecentIntentAfterSmallPauseBeforeRelease() {
        let observer = MascotInteractionObserver()

        let velocity = observer.releaseVelocityForTesting(samples: [
            (CGPoint(x: 0, y: 0), 0.00),
            (CGPoint(x: 80, y: 0), 0.04),
            (CGPoint(x: 160, y: 0), 0.08),
            (CGPoint(x: 160.5, y: 0), 0.12),
            (CGPoint(x: 160.7, y: 0), 0.16),
        ])

        XCTAssertGreaterThan(velocity.dx, 0)
        XCTAssertEqual(velocity.dy, 0, accuracy: 0.001)
        XCTAssertGreaterThan(velocity.magnitude, 500)
    }

    func testReleaseVelocityUsesFinalOriginForReleaseDirection() {
        let observer = MascotInteractionObserver()

        let velocity = observer.releaseVelocityForTesting(samples: [
            (CGPoint(x: 0, y: 0), 0.00),
            (CGPoint(x: 120, y: 0), 0.04),
            (CGPoint(x: 115, y: 0), 0.08),
            (CGPoint(x: 90, y: 0), 0.12),
        ])

        XCTAssertLessThan(velocity.dx, 0)
        XCTAssertEqual(velocity.dy, 0, accuracy: 0.001)
    }

    func testSmallPlacementCorrectionDoesNotCreateInertiaVelocity() {
        let observer = MascotInteractionObserver()
        var origin = CGPoint(x: 0, y: 0)
        observer.originProvider = { origin }

        observer.dragBegan()
        origin = CGPoint(x: 36, y: 0)
        RunLoop.current.run(until: Date().addingTimeInterval(0.04))

        let intent = observer.dragEnded(at: CGPoint(x: 40, y: 0))

        XCTAssertEqual(intent, .place)
    }

    func testSlowDragKeepsReleaseVelocityProportionalToMovement() {
        let observer = MascotInteractionObserver()

        let velocity = observer.releaseVelocityForTesting(samples: [
            (CGPoint(x: 0, y: 0), 0.00),
            (CGPoint(x: 20, y: 0), 0.25),
            (CGPoint(x: 40, y: 0), 0.50),
            (CGPoint(x: 60, y: 0), 0.75),
            (CGPoint(x: 80, y: 0), 1.00),
        ])

        XCTAssertEqual(velocity.dx, 80, accuracy: 0.001)
        XCTAssertEqual(velocity.dy, 0, accuracy: 0.001)
    }

    func testTinyRecentSampleGapDoesNotCreateFakeHugeReleaseVelocity() {
        let observer = MascotInteractionObserver()

        let velocity = observer.releaseVelocityForTesting(samples: [
            (CGPoint(x: 0, y: 0), 0.00),
            (CGPoint(x: 20, y: 0), 0.04),
            (CGPoint(x: 40, y: 0), 0.08),
            (CGPoint(x: 60, y: 0), 0.12),
            (CGPoint(x: 62, y: 0), 0.121),
        ])

        XCTAssertLessThan(velocity.magnitude, 800)
    }

    func testSlowDragReturnsPlaceIntent() {
        let observer = MascotInteractionObserver()

        let intent = observer.releaseIntentForTesting(samples: [
            (CGPoint(x: 0, y: 0), 0.00),
            (CGPoint(x: 20, y: 0), 0.25),
            (CGPoint(x: 40, y: 0), 0.50),
            (CGPoint(x: 60, y: 0), 0.75),
            (CGPoint(x: 80, y: 0), 1.00),
        ])

        XCTAssertEqual(intent, .place)
    }

    func testFastDragReturnsBoundedFlickIntent() {
        let observer = MascotInteractionObserver()

        let intent = observer.releaseIntentForTesting(samples: [
            (CGPoint(x: 0, y: 0), 0.00),
            (CGPoint(x: 80, y: 0), 0.04),
            (CGPoint(x: 160, y: 0), 0.08),
            (CGPoint(x: 240, y: 0), 0.12),
        ])

        guard case let .flick(direction, strength) = intent else {
            return XCTFail("Expected flick intent")
        }
        XCTAssertGreaterThan(direction.dx, 0)
        XCTAssertEqual(direction.dy, 0, accuracy: 0.001)
        XCTAssertGreaterThan(strength, 0)
        XCTAssertLessThanOrEqual(strength, 1)
    }
}
