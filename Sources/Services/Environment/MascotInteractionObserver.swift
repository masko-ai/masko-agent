import AppKit
import Foundation

struct MascotHoverContext {
    let isInsideInteractiveRegion: Bool
    let diagnostics: [String: Any]
}

/// Interactive signals: hover, click, double-click, grab, pickup, shake,
/// drop, fling.
///
/// Unlike the other EnvironmentObserver subclasses this one doesn't watch
/// the OS — it watches the user interacting with the mascot. The view
/// layer (MascotPlayerOverlayView) and the overlay panel (OverlayPanel)
/// feed it events via dedicated methods; it debounces, thresholds, and
/// emits state-machine inputs.
///
/// Emitted inputs:
///
/// Hover (paired state + edges):
///   - `interactive::hovering` / `interactive::hoverStart` / `interactive::hoverEnd`
///
/// Click:
///   - `interactive::doubleClicked` (trigger, 2 s auto-reset) — fires when two
///     clicks land within `doubleClickThreshold` of each other.
///   - Single clicks are still handled by `MascotPlayerRuntime.handleClick`
///     (setting the `interactive::clicked` input); this observer does not touch
///     that path.
///
/// Drag:
///   - `interactive::grabbing` (state) — true while the user is holding the
///     mascot panel, even before movement crosses the pickup threshold.
///   - `interactive::pickedUp` (trigger) — fires once when the drag distance
///     exceeds `dragMovementThreshold`. Guards against click-as-drag
///     false positives.
///   - `interactive::heldShaking` (state) — true while a picked-up mascot is
///     being moved back and forth quickly enough to read as shaking.
///   - `interactive::heldShakeIntensity` (number) — recent shake strength in
///     points per second, published when `heldShaking` turns true or refreshes.
///   - `interactive::dropped` (trigger) — fires on mouse-up after a real drag
///     if release velocity was below `flingVelocityThreshold`.
///   - `interactive::flung` (trigger) — fires on mouse-up with release
///     velocity >= threshold. Use for "yelp + tumble" reactions.
///
/// Design notes:
///
///   - We never emit `isDragging` as a state. Raw `isMovableByWindowBackground`
///     drag detection misfires on plain clicks and can stick if mouse-up
///     routes away. Edge triggers are reliable by construction (auto-reset
///     in 2 s, can't get stuck).
///   - Velocity sampling uses a 60 Hz Timer polling the panel's frame
///     origin while a drag is in progress. macOS handles the actual
///     window move; we only observe.
@MainActor
@Observable
final class MascotInteractionObserver: EnvironmentObserver {
    @ObservationIgnored
    var onInputChanged: ((String, ConditionValue) -> Void)?

    /// Called by the observer to read the panel's current origin during
    /// a drag. Set by OverlayManager once the panel exists.
    @ObservationIgnored
    var originProvider: (() -> CGPoint?)?

    /// Current mascot hover context from the actual overlay panel. SwiftUI
    /// `.onHover` is rectangular; this provider turns it into semantic
    /// mascot hover by checking the current mask/passthrough geometry.
    @ObservationIgnored
    var hoverContextProvider: (() -> MascotHoverContext?)?

    /// Sends the interaction rollup. A seam for tests.
    @ObservationIgnored
    var track: (AnalyticsEvent, [String: Any]) -> Void = { event, properties in
        AnalyticsService.shared.track(event, properties: properties)
    }

    /// Render-only affordance for the overlay view. This mirrors the raw
    /// grab hold state and deliberately does not affect physics or placement.
    private(set) var isGrabVisualActive = false

    // MARK: - Tunable thresholds

    /// How close two taps must be to count as a double-click.
    private let doubleClickThreshold: TimeInterval = 0.3
    /// Drag must move at least this many points before we say the user
    /// picked the mascot up. Filters out clicks that AppKit reports as
    /// mouse-down events on the panel.
    private let dragMovementThreshold: CGFloat = 6
    /// Drag must move at least this far before release flick is allowed.
    /// This lets users make small placement corrections without the mascot
    /// gliding away from the exact spot they chose.
    private let inertiaMovementThreshold: CGFloat = 56
    /// Ignore tiny final deltas when inferring release direction so hover
    /// jitter does not override an intentional drag direction.
    private let releaseDirectionDistanceThreshold: CGFloat = 2
    /// pts/s magnitude above which a release counts as a fling.
    private let flingVelocityThreshold: CGFloat = 1200
    /// Velocity candidates are computed over recent sample windows.
    private let velocityWindow = 10
    /// Minimum time span used for release velocity. Very short mouse-up
    /// sample gaps can create fake multi-thousand px/s velocities.
    private let releaseVelocityMinimumDuration: TimeInterval = 0.08
    /// Recent window used to detect back-and-forth shake movement while held.
    private let heldShakeWindow: TimeInterval = 0.7
    /// Direction changes below this distance are treated as pointer jitter.
    private let heldShakeSegmentDistanceThreshold: CGFloat = 8
    /// Minimum total recent movement before a held drag can count as shaking.
    private let heldShakeMinimumTravel: CGFloat = 48
    /// Minimum number of meaningful direction reversals inside the recent
    /// window. Two reversals means left-right-left or right-left-right.
    private let heldShakeMinimumReversals = 2
    /// Minimum recent speed before back-and-forth movement counts as shaking.
    private let heldShakeMinimumSpeed: CGFloat = 360
    /// Keep the state true briefly after the latest shake-like sample so the
    /// graph can sustain the held-shake loop between sampled peaks.
    private let heldShakeHoldDuration: TimeInterval = 0.45
    /// Hover must be stable long enough to read as intentional. This filters
    /// one-frame edge crossings from panel movement or rectangular view hover.
    private let hoverActivationDwell: TimeInterval = 0.16

    // MARK: - Internal state

    private var lastTapTime: Date?
    private var lastHoverState: Bool?

    private struct Sample { let origin: CGPoint; let time: Date }
    private var dragSamples: [Sample] = []
    private var dragStartOrigin: CGPoint?
    private var isGrabbing = false
    /// True for the rest of the current drag after the pickup edge fires.
    /// Reset ONLY in `finalizeDrag()` — not in `dragBegan()` — so the
    /// previous drag can always be cleanly finalized if its mouse-up was
    /// lost.
    private var hasFiredPickupThisDrag = false
    private var sampleTimer: Timer?
    private var isHeldShaking = false
    private var heldShakeClearTask: Task<Void, Never>?
    private var hoverActivationTask: Task<Void, Never>?
    private var hoverCandidateGeneration = 0
    private static let analyticsRollupInterval: TimeInterval = 300
    private var analyticsWindowStartedAt = Date()
    private var grabStartedAt: Date?
    private var totalGrabSeconds: TimeInterval = 0
    private var grabCount = 0
    private var pickupCount = 0
    private var dropCount = 0
    private var flingCount = 0
    private var shakeCount = 0
    /// Single clicks on the mascot: a double-click counts in
    /// `doubleClickCount` only.
    private var clickCount = 0
    private var doubleClickCount = 0
    private var hoverStartCount = 0
    private var rejectedClickCount = 0

    // MARK: - Hover

    /// Called from the SwiftUI view's `.onHover` modifier.
    func hoverChanged(_ isOver: Bool) {
        let context = currentHoverContext()
        logHoverChanged(isOver, context: context)

        guard isOver else {
            cancelPendingHoverActivation()
            setHoverActive(false)
            return
        }

        guard context.isInsideInteractiveRegion else {
            cancelPendingHoverActivation()
            setHoverActive(false)
            return
        }

        scheduleHoverActivation()
    }

    private func scheduleHoverActivation() {
        hoverActivationTask?.cancel()
        hoverCandidateGeneration += 1
        let generation = hoverCandidateGeneration
        let dwell = hoverActivationDwell

        hoverActivationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(dwell * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.activateHoverIfStillValid(generation: generation)
        }
    }

    private func activateHoverIfStillValid(generation: Int) {
        guard generation == hoverCandidateGeneration else { return }
        let context = currentHoverContext()
        logHoverDwellElapsed(context: context)
        guard context.isInsideInteractiveRegion else { return }
        setHoverActive(true)
    }

    private func cancelPendingHoverActivation() {
        hoverCandidateGeneration += 1
        hoverActivationTask?.cancel()
        hoverActivationTask = nil
    }

    private func setHoverActive(_ value: Bool) {
        guard value || lastHoverState != nil else { return }
        if value, lastHoverState != true {
            hoverStartCount += 1
            flushInteractionRollupIfNeeded()
        }
        emitPaired(
            state: MascotRawInput.Interactive.hovering,
            entered: MascotRawInput.Interactive.hoverStart,
            exited: MascotRawInput.Interactive.hoverEnd,
            value: value,
            last: &lastHoverState
        )
    }

    private func currentHoverContext() -> MascotHoverContext {
        if let context = hoverContextProvider?() {
            return context
        }
        return MascotHoverContext(isInsideInteractiveRegion: true, diagnostics: [:])
    }

    // MARK: - Click / double-click

    /// Called from the SwiftUI view's `.onTapGesture`. `handleClick` on
    /// the player runtime is still called separately for the `clicked`
    /// input. This method is purely for double-click timing and the
    /// rollup's click count.
    func tapped() {
        let now = Date()
        if let last = lastTapTime, now.timeIntervalSince(last) < doubleClickThreshold {
            // The first tap was counted as a single click; it was half of
            // this double-click. (When a rollup was sent between the two
            // taps, that one keeps it.)
            clickCount = max(0, clickCount - 1)
            doubleClickCount += 1
            flushInteractionRollupIfNeeded(now: now)
            emitPulse(MascotRawInput.Interactive.doubleClicked)
            lastTapTime = nil  // prevent triple-click from firing another double
        } else {
            clickCount += 1
            lastTapTime = now
            flushInteractionRollupIfNeeded(now: now)
        }
    }

    /// Called when the mascot panel swallowed a mouse-down that landed
    /// outside the interactive mask region. Rolled up to analytics so a
    /// mascot that stops catching clicks in the field is measurable.
    func mouseDownRejected() {
        rejectedClickCount += 1
        MaskoDeveloperTimeline.shared.emit(
            .mascotInteractionEvent,
            source: "mascot-interaction",
            level: .detail,
            details: [
                "name": .string("mouse_down_rejected"),
                "rejected_in_window": .int(rejectedClickCount)
            ]
        )
        flushInteractionRollupIfNeeded()
    }

    // MARK: - Drag lifecycle

    /// Called by OverlayPanel on left-mouse-down. If a previous drag is
    /// still "live" (sample timer running or pickup fired without a
    /// matching release), clear that stale sampling state before starting
    /// the new hold. A new mouse-down is not itself release evidence, so this
    /// path must not emit `dropped` or `flung`.
    func dragBegan() {
        if sampleTimer != nil || hasFiredPickupThisDrag {
            cancelStaleDragForNewBegin()
        }

        logDragLifecycle("drag_began")
        setGrabbing(true)

        guard let provider = originProvider else { return }
        dragStartOrigin = provider()
        dragSamples.removeAll()
        if let origin = dragStartOrigin {
            appendDragSample(origin)
        }
        sampleTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sampleDrag() }
        }
    }

    private func sampleDrag() {
        guard let provider = originProvider, let now = provider() else { return }
        appendDragSample(now)

        if !hasFiredPickupThisDrag, let start = dragStartOrigin {
            let dx = now.x - start.x, dy = now.y - start.y
            if dx * dx + dy * dy >= dragMovementThreshold * dragMovementThreshold {
                hasFiredPickupThisDrag = true
                pickupCount += 1
                flushInteractionRollupIfNeeded()
                emitPulse(MascotRawInput.Interactive.pickedUp)
            }
        }

        updateHeldShakeState()
    }

    private func appendDragSample(_ origin: CGPoint) {
        dragSamples.append(Sample(origin: origin, time: Date()))
        if dragSamples.count > 60 { dragSamples.removeFirst(dragSamples.count - 60) }
    }

    /// Called by OverlayPanel on left-mouse-up.
    func dragEnded(at finalOrigin: CGPoint) -> DragReleaseIntent {
        appendDragSample(finalOrigin)
        logDragLifecycle("drag_ended")
        return finalizeDrag(reason: "mouse_up")
    }

    /// Invalidate the drag sample timer and clear transient state.
    /// Idempotent — safe to call from `AppStore.stop()` whether a drag is
    /// in progress or not. Does NOT fire pickup/drop/fling on teardown.
    func stop() {
        flushInteractionRollup(force: true)
        sampleTimer?.invalidate()
        sampleTimer = nil
        cancelPendingHoverActivation()
        setHeldShaking(false, intensity: nil)
        dragSamples.removeAll()
        dragStartOrigin = nil
        hasFiredPickupThisDrag = false
        setGrabbing(false)
        lastTapTime = nil
        lastHoverState = nil
    }

    /// Centralised cleanup for real release: stop sampling, emit drop/fling if
    /// a pickup fired this drag, reset state. Safe to call multiple times.
    @discardableResult
    private func finalizeDrag(reason: String) -> DragReleaseIntent {
        logDragLifecycle("drag_finalize", fields: ["reason": reason])
        sampleTimer?.invalidate()
        sampleTimer = nil

        var intent: DragReleaseIntent = .place
        if hasFiredPickupThisDrag {
            let releaseVelocity = computeReleaseVelocityVector()
            if releaseVelocity.magnitude >= flingVelocityThreshold {
                flingCount += 1
                logDragLifecycle(
                    "drag_release_trigger",
                    fields: ["trigger": MascotRawInput.Interactive.flung, "reason": reason]
                )
                emitPulse(MascotRawInput.Interactive.flung)
            } else {
                dropCount += 1
                logDragLifecycle(
                    "drag_release_trigger",
                    fields: ["trigger": MascotRawInput.Interactive.dropped, "reason": reason]
                )
                emitPulse(MascotRawInput.Interactive.dropped)
            }
            intent = releaseIntent(for: releaseVelocity)
        }

        setHeldShaking(false, intensity: nil)
        flushInteractionRollupIfNeeded()
        dragSamples.removeAll()
        dragStartOrigin = nil
        hasFiredPickupThisDrag = false
        setGrabbing(false)
        return intent
    }

    private func cancelStaleDragForNewBegin() {
        logDragLifecycle("drag_cancel_stale_for_new_begin")
        sampleTimer?.invalidate()
        sampleTimer = nil
        setHeldShaking(false, intensity: nil)
        dragSamples.removeAll()
        dragStartOrigin = nil
        hasFiredPickupThisDrag = false
    }

    private func setGrabbing(_ value: Bool) {
        guard isGrabbing != value else { return }
        let now = Date()
        if value {
            grabCount += 1
            grabStartedAt = now
        } else if let grabStartedAt {
            totalGrabSeconds += max(0, now.timeIntervalSince(grabStartedAt))
            self.grabStartedAt = nil
        }
        isGrabbing = value
        isGrabVisualActive = value
        emit(MascotRawInput.Interactive.grabbing, .bool(value))
        flushInteractionRollupIfNeeded(now: now)
    }

    private func updateHeldShakeState() {
        guard hasFiredPickupThisDrag else { return }
        guard let signal = computeHeldShakeSignal() else { return }

        setHeldShaking(true, intensity: Double(signal.speed))
        heldShakeClearTask?.cancel()
        let holdDuration = heldShakeHoldDuration
        heldShakeClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(holdDuration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.setHeldShaking(false, intensity: nil)
        }
    }

    private func setHeldShaking(_ value: Bool, intensity: Double?) {
        if !value {
            heldShakeClearTask?.cancel()
            heldShakeClearTask = nil
        }
        if let intensity {
            emit(MascotRawInput.Interactive.heldShakeIntensity, .number(intensity))
        }
        guard isHeldShaking != value else { return }
        isHeldShaking = value
        if value {
            shakeCount += 1
            flushInteractionRollupIfNeeded()
        }
        emit(MascotRawInput.Interactive.heldShaking, .bool(value))
    }

    private struct HeldShakeSignal {
        let reversals: Int
        let travel: CGFloat
        let speed: CGFloat
    }

    private func computeHeldShakeSignal() -> HeldShakeSignal? {
        guard dragSamples.count >= 4 else { return nil }
        let now = dragSamples.last?.time ?? Date()
        let recent = dragSamples.filter { now.timeIntervalSince($0.time) <= heldShakeWindow }
        guard recent.count >= 4, let first = recent.first, let last = recent.last else { return nil }

        let duration = last.time.timeIntervalSince(first.time)
        guard duration > 0 else { return nil }

        var previousAxisDirection: Int?
        var reversals = 0
        var travel: CGFloat = 0

        for pair in zip(recent, recent.dropFirst()) {
            let dx = pair.1.origin.x - pair.0.origin.x
            let dy = pair.1.origin.y - pair.0.origin.y
            let distance = (dx * dx + dy * dy).squareRoot()
            guard distance >= heldShakeSegmentDistanceThreshold else { continue }

            travel += distance
            let axisDirection: Int
            if abs(dx) >= abs(dy) {
                axisDirection = dx > 0 ? 1 : -1
            } else {
                axisDirection = dy > 0 ? 2 : -2
            }

            if let previousAxisDirection,
               axisDirection == -previousAxisDirection {
                reversals += 1
            }
            previousAxisDirection = axisDirection
        }

        let speed = travel / CGFloat(duration)
        guard reversals >= heldShakeMinimumReversals,
              travel >= heldShakeMinimumTravel,
              speed >= heldShakeMinimumSpeed
        else {
            return nil
        }
        return HeldShakeSignal(reversals: reversals, travel: travel, speed: speed)
    }

    // MARK: - Velocity math

    /// pts / second from the latest meaningful movement segment. Direction
    /// and speed come from the same recent segment so slow placement drags
    /// do not inherit an earlier high-speed sample.
    private func computeReleaseVelocityVector() -> CGVector {
        guard dragSamples.count >= 2 else { return .zero }
        if let start = dragStartOrigin, let end = dragSamples.last?.origin {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let distance = (dx * dx + dy * dy).squareRoot()
            guard distance >= inertiaMovementThreshold else { return .zero }
        }

        let window = Swift.min(velocityWindow, dragSamples.count)
        let recent = dragSamples.suffix(window)

        guard let last = recent.last else { return .zero }
        guard let direction = latestMeaningfulDirection(in: Array(recent)) else { return .zero }
        for sample in recent.dropLast().reversed() {
            let dt = last.time.timeIntervalSince(sample.time)
            guard dt >= releaseVelocityMinimumDuration else { continue }

            let dx = last.origin.x - sample.origin.x
            let dy = last.origin.y - sample.origin.y
            let distance = (dx * dx + dy * dy).squareRoot()
            guard distance >= releaseDirectionDistanceThreshold else { continue }
            let speed = distance / CGFloat(dt)
            let velocity = CGVector(dx: direction.dx * speed, dy: direction.dy * speed)
            #if DEBUG
            NSLog(
                "[interaction] release velocity distance=%d dt=%.2f speed=%d",
                Int(distance),
                dt,
                Int(velocity.magnitude)
            )
            #endif
            return velocity
        }
        return .zero
    }

    private func latestMeaningfulDirection(in samples: [Sample]) -> CGVector? {
        guard let last = samples.last else { return nil }
        for sample in samples.dropLast().reversed() {
            let dx = last.origin.x - sample.origin.x
            let dy = last.origin.y - sample.origin.y
            let distance = (dx * dx + dy * dy).squareRoot()
            guard distance >= releaseDirectionDistanceThreshold else { continue }
            return CGVector(dx: dx / distance, dy: dy / distance)
        }
        return nil
    }

    private func releaseIntent(for velocity: CGVector) -> DragReleaseIntent {
        let speed = velocity.magnitude
        guard speed >= 220 else { return .place }
        return .flick(
            direction: CGVector(dx: velocity.dx / speed, dy: velocity.dy / speed),
            strength: min(1, max(0, (speed - 220) / (900 - 220)))
        )
    }

    #if DEBUG
    func seedActivePickedUpDragForTesting(samples: [(origin: CGPoint, time: TimeInterval)]) {
        sampleTimer?.invalidate()
        sampleTimer = nil
        dragSamples = samples.map {
            Sample(origin: $0.origin, time: Date(timeIntervalSinceReferenceDate: $0.time))
        }
        dragStartOrigin = dragSamples.first?.origin
        hasFiredPickupThisDrag = true
        isGrabbing = true
        isGrabVisualActive = true
    }

    func releaseVelocityForTesting(samples: [(origin: CGPoint, time: TimeInterval)]) -> CGVector {
        let previousSamples = dragSamples
        dragSamples = samples.map {
            Sample(origin: $0.origin, time: Date(timeIntervalSinceReferenceDate: $0.time))
        }
        defer { dragSamples = previousSamples }
        return computeReleaseVelocityVector()
    }

    func releaseIntentForTesting(samples: [(origin: CGPoint, time: TimeInterval)]) -> DragReleaseIntent {
        let velocity = releaseVelocityForTesting(samples: samples)
        return releaseIntent(for: velocity)
    }

    func heldShakeSignalForTesting(samples: [(origin: CGPoint, time: TimeInterval)]) -> (reversals: Int, travel: CGFloat, speed: CGFloat)? {
        let previousSamples = dragSamples
        dragSamples = samples.map {
            Sample(origin: $0.origin, time: Date(timeIntervalSinceReferenceDate: $0.time))
        }
        defer { dragSamples = previousSamples }
        guard let signal = computeHeldShakeSignal() else { return nil }
        return (signal.reversals, signal.travel, signal.speed)
    }
    #endif

    private func flushInteractionRollupIfNeeded(now: Date = Date()) {
        guard now.timeIntervalSince(analyticsWindowStartedAt) >= Self.analyticsRollupInterval else { return }
        flushInteractionRollup(now: now, force: false)
    }

    private func flushInteractionRollup(now: Date = Date(), force: Bool) {
        if let grabStartedAt {
            totalGrabSeconds += max(0, now.timeIntervalSince(grabStartedAt))
            self.grabStartedAt = now
        }
        let totalEvents = grabCount + pickupCount + dropCount + flingCount + shakeCount + clickCount
            + doubleClickCount + hoverStartCount + rejectedClickCount
        guard totalEvents > 0 || totalGrabSeconds > 0 else { return }
        track(.mascotInteractionRollup, [
            "window_start_ms": Int(analyticsWindowStartedAt.timeIntervalSince1970 * 1000),
            "window_end_ms": Int(now.timeIntervalSince1970 * 1000),
            "window_seconds": Int(now.timeIntervalSince(analyticsWindowStartedAt)),
            "grabs": grabCount,
            "pickups": pickupCount,
            "drops": dropCount,
            "flings": flingCount,
            "shakes": shakeCount,
            "clicks": clickCount,
            "double_clicks": doubleClickCount,
            "hover_starts": hoverStartCount,
            "rejected_clicks": rejectedClickCount,
            "grab_seconds": Int(totalGrabSeconds),
        ])
        analyticsWindowStartedAt = now
        totalGrabSeconds = 0
        grabCount = 0
        pickupCount = 0
        dropCount = 0
        flingCount = 0
        shakeCount = 0
        clickCount = 0
        doubleClickCount = 0
        hoverStartCount = 0
        rejectedClickCount = 0
    }

    private func logDragLifecycle(_ event: String, fields: [String: Any] = [:]) {
        var payload = fields
        payload["sample_count"] = dragSamples.count
        payload["has_pickup"] = hasFiredPickupThisDrag
        payload["has_sample_timer"] = sampleTimer != nil
        payload["is_grabbing"] = isGrabbing
        payload["is_held_shaking"] = isHeldShaking
        payload["name"] = event
        MaskoDeveloperTimeline.shared.emit(
            .mascotInteractionEvent,
            source: "mascot-interaction",
            level: .detail,
            details: MaskoDeveloperTimeline.details(payload)
        )
    }

    private func logHoverChanged(_ isOver: Bool, context: MascotHoverContext) {
        var payload = context.diagnostics
        payload["is_over"] = isOver
        payload["semantic_inside_interactive_region"] = context.isInsideInteractiveRegion
        payload["previous_hover_state"] = lastHoverState.map { $0 ? "true" : "false" } ?? "nil"
        payload["source"] = "swiftui_on_hover"
        payload["name"] = "hover_changed"
        MaskoDeveloperTimeline.shared.emit(
            .mascotInteractionEvent,
            source: "mascot-interaction",
            level: .detail,
            details: MaskoDeveloperTimeline.details(payload)
        )
    }

    private func logHoverDwellElapsed(context: MascotHoverContext) {
        var payload = context.diagnostics
        payload["semantic_inside_interactive_region"] = context.isInsideInteractiveRegion
        payload["previous_hover_state"] = lastHoverState.map { $0 ? "true" : "false" } ?? "nil"
        payload["name"] = "hover_dwell_elapsed"
        MaskoDeveloperTimeline.shared.emit(
            .mascotInteractionEvent,
            source: "mascot-interaction",
            level: .detail,
            details: MaskoDeveloperTimeline.details(payload)
        )
    }
}
