import AppKit

extension CGVector {
    var magnitude: CGFloat {
        (dx * dx + dy * dy).squareRoot()
    }
}

struct MaskInsets: Equatable {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    var left: CGFloat = 0
    var right: CGFloat = 0

    static let zero = MaskInsets()
}

/// Mask insets as fractions of the panel side (0...1). A distinct type so
/// pixel insets can't be passed where fractions are expected - mixing the two
/// is how the clickable region once collapsed to a sliver after a resize.
struct NormalizedMaskInsets: Equatable {
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    var left: CGFloat = 0
    var right: CGFloat = 0

    static let zero = NormalizedMaskInsets()

    /// Pixel insets for a square panel side.
    func scaled(by side: CGFloat) -> MaskInsets {
        MaskInsets(top: top * side, bottom: bottom * side, left: left * side, right: right * side)
    }

    /// Pixel insets for an arbitrary content size (vertical insets follow
    /// height, horizontal insets follow width).
    func scaled(to size: CGSize) -> MaskInsets {
        MaskInsets(
            top: top * size.height,
            bottom: bottom * size.height,
            left: left * size.width,
            right: right * size.width
        )
    }
}

enum PhysicsActivityReason: String, CaseIterable, Equatable {
    case settlement
    case placementAnimation
    case releaseGlide
    case edgeMovement
    case gravity
}

struct PhysicsClockDiagnostics: Equatable {
    let isRunning: Bool
    let activeReasons: [PhysicsActivityReason]
    let startCount: Int
    let stopCount: Int
    let frameCount: Int
}

@MainActor
final class PhysicsEngine {

    // MARK: - Position & Velocity

    var position: CGPoint = .zero
    private var velocity: CGVector = .zero
    private(set) var isGrounded = false

    // MARK: - Config

    private var gravity: CGFloat = 0
    private var bounce: CGFloat = 0
    private(set) var maskInsets: MaskInsets = .zero
    private(set) var maskInsetsValid = false
    private var panelSize: CGFloat = 150

    // MARK: - Edge movement

    private var currentMovement: EdgeMovement?
    private var edgeStartTime: CFTimeInterval = 0
    private var edgeDuration: Double = 0
    private var isLoop = false
    private var edgeStartPosition: CGPoint = .zero
    private var placementAnimation: PlacementAnimation?
    /// Collisions that already fired during the current edge (prevents keyframe zigzag re-triggers)
    private var collisionsFiredThisEdge: Set<String> = []

    // MARK: - Screen bounds

    private var screenBounds: NSRect = .zero
    private(set) var screenBoundsRefreshCount = 0
    private var lastStatusLog: CFTimeInterval = 0
    #if DEBUG
    private static let verbosePhysicsLogsEnabled =
        ProcessInfo.processInfo.environment["MASKO_VERBOSE_PHYSICS_LOGS"] == "1"
    #endif

    // MARK: - Frame clock

    private let frameClock: any PhysicsFrameClock
    private let now: () -> CFTimeInterval
    private var isStarted = false
    private var isStopped = false
    private var needsSettlementFrame = false
    private var activeReasons: [PhysicsActivityReason] = []
    private var clockStartCount = 0
    private var clockStopCount = 0
    private var frameCount = 0

    // MARK: - Release glide

    private struct ReleaseGlide {
        let start: CGPoint
        let target: CGPoint
        var elapsed: TimeInterval = 0
    }

    private let releaseGlideMaxDistance: CGFloat = 88
    private let releaseGlideDuration: TimeInterval = 0.18
    private var releaseGlide: ReleaseGlide?

    // MARK: - Callbacks

    var onPositionChanged: ((CGPoint) -> Void)?
    var onCollision: ((String) -> Void)?
    /// Resolves the screen the mascot panel currently lives on. Without it,
    /// bounds fall back to NSScreen.main, which is wrong on multi-display
    /// setups and after display geometry changes.
    var screenResolver: (() -> NSScreen?)?

    // MARK: - Init

    init(
        frameClock: (any PhysicsFrameClock)? = nil,
        now: @escaping () -> CFTimeInterval = { CACurrentMediaTime() }
    ) {
        let resolvedClock = frameClock ?? DisplayLinkPhysicsFrameClock()
        self.frameClock = resolvedClock
        self.now = now
        resolvedClock.onFrame = { [weak self] dt in
            self?.update(dt: dt)
        }
    }

    var clockDiagnostics: PhysicsClockDiagnostics {
        PhysicsClockDiagnostics(
            isRunning: frameClock.isRunning,
            activeReasons: activeReasons,
            startCount: clockStartCount,
            stopCount: clockStopCount,
            frameCount: frameCount
        )
    }

    func configure(physics: PhysicsConfig?, panelSize: CGFloat) {
        self.gravity = CGFloat(physics?.gravity ?? 0)
        self.bounce = CGFloat(physics?.bounce ?? 0)
        self.panelSize = panelSize
        reconcileFrameClock()
    }

    /// Update mask insets and snap position so the mascot doesn't briefly float/fall.
    /// Pixel insets come from the current panel size, as on resize, so a
    /// resize between the request and the result cannot leave stale pixels.
    func updateMaskInsets(_ normalized: NormalizedMaskInsets) {
        let wasOnGround = isGrounded
        normalizedInsets = normalized
        maskInsets = normalized.scaled(by: panelSize)
        maskInsetsValid = true

        // If grounded, snap position so feet stay on ground with new insets
        if wasOnGround {
            position.y = screenBounds.minY - maskInsets.bottom
            isGrounded = true
        }
        requestSettlementFrame()
    }

    func invalidateMaskInsets() {
        maskInsetsValid = false
    }

    /// Normalized mask fractions (0-1), used to recompute pixel insets on resize
    private(set) var normalizedInsets: NormalizedMaskInsets = .zero

    func updatePanelSize(_ size: CGFloat) {
        self.panelSize = size
        // Recompute pixel insets from cached fractions
        maskInsets = normalizedInsets.scaled(by: size)
        requestSettlementFrame()
    }

    func updateScreenBounds() {
        screenBoundsRefreshCount += 1
        let resolvedScreen = screenResolver?()
        let screen = resolvedScreen ?? NSScreen.main
        let full = screen?.frame ?? .zero
        let visible = screen?.visibleFrame ?? .zero
        // Ground = actual screen bottom (y=0). Mascot feet touch screen edge.
        // Horizontal bounds from visibleFrame (respects menu bar width).
        let bounds = NSRect(
            x: visible.minX,
            y: full.minY,
            width: visible.width,
            height: full.maxY - full.minY
        )
        if bounds != screenBounds {
            MaskoDeveloperTimeline.shared.emit(
                .mascotPhysicsEvent,
                source: "mascot-physics",
                level: .detail,
                details: [
                    "name": .string("screen_bounds_refreshed"),
                    "x": .double(Double(bounds.minX)),
                    "y": .double(Double(bounds.minY)),
                    "width": .double(Double(bounds.width)),
                    "height": .double(Double(bounds.height)),
                    "resolver_screen": .bool(resolvedScreen != nil)
                ]
            )
            screenBounds = bounds
            requestSettlementFrame()
        }
    }

    // MARK: - Edge movement

    func setEdgeMovement(_ movement: EdgeMovement?, duration: Double, isLoop: Bool) {
        self.currentMovement = movement
        self.edgeDuration = duration
        self.isLoop = isLoop
        self.edgeStartTime = now()
        self.edgeStartPosition = position

        // Pre-populate collisionsFiredThisEdge with current wall contacts
        // so starting AT a wall doesn't immediately fire a collision trigger
        let insets = maskInsets
        var preFired: Set<String> = []
        if position.x + panelSize - insets.right >= screenBounds.maxX { preFired.insert("hitRight"); wasAtRight = true }
        if position.x + insets.left <= screenBounds.minX { preFired.insert("hitLeft"); wasAtLeft = true }
        if position.y + panelSize - insets.top >= screenBounds.maxY { preFired.insert("hitTop"); wasAtTop = true }
        self.collisionsFiredThisEdge = preFired
        reconcileFrameClock()
    }

    func clearMovement() {
        currentMovement = nil
        velocity.dx = 0
        reconcileFrameClock()
    }

    func place(at point: CGPoint, animated: Bool, duration: TimeInterval = 0.25) {
        velocity = .zero
        isGrounded = false
        updateScreenBounds()

        guard animated, isStarted, position != point else {
            placementAnimation = nil
            position = point
            resetActiveMovementOrigin()
            onPositionChanged?(position)
            requestSettlementFrame()
            return
        }

        placementAnimation = PlacementAnimation(
            start: position,
            target: point,
            startedAt: now(),
            duration: max(0.05, duration)
        )
        reconcileFrameClock()
    }

    // MARK: - Start / Stop

    func start(at position: CGPoint) {
        guard !isStopped else { return }
        self.position = position
        updateScreenBounds()


        // Initialize collision state from starting position so we don't fire
        // false events on the first frame
        let insets = maskInsets
        let visibleMinX = position.x + insets.left
        let visibleMaxX = position.x + panelSize - insets.right
        let visibleMinY = position.y + insets.bottom
        wasAtRight = visibleMaxX >= screenBounds.maxX
        wasAtLeft = visibleMinX <= screenBounds.minX
        wasAtTop = false
        wasBlocked = false
        isGrounded = visibleMinY <= screenBounds.minY
        isStarted = true
        needsSettlementFrame = true
        reconcileFrameClock()
    }

    func stop() {
        guard !isStopped else { return }
        isStarted = false
        isStopped = true
        stopFrameClock(reasons: [])
        frameClock.invalidate()
    }

    // MARK: - Drag handling

    private var isDragging = false

    func beginDrag() {
        isDragging = true
        releaseGlide = nil
        reconcileFrameClock()
    }

    func endDrag(at point: CGPoint, releaseIntent: DragReleaseIntent = .place) {
        // The OS drag may have crossed onto another display or display
        // geometry may have changed since launch; without a refresh the
        // collision clamp yanks the mascot back into stale bounds.
        updateScreenBounds()
        position = point
        velocity = .zero
        isDragging = false
        resetActiveMovementOrigin()
        startReleaseGlide(releaseIntent)
        needsSettlementFrame = true
        reconcileFrameClock()
        // Don't set isGrounded here - let checkCollisions() detect the
        // actual state on the next frame and fire the correct event.
        // Setting it directly bypasses the wasGrounded change detection.
    }

    // MARK: - External position changes (restore)

    func setPosition(_ point: CGPoint) {
        position = point
        isGrounded = false
        velocity = .zero
        placementAnimation = nil
        releaseGlide = nil
        resetActiveMovementOrigin()
        requestSettlementFrame()
    }

    // MARK: - Update

    #if DEBUG
    // Test hook only. Uses the same path as the display link; no extra runtime
    // timer or background work is added by drag inertia.
    func stepForTesting(dt: TimeInterval) {
        update(dt: dt)
    }

    func setScreenBoundsForTesting(_ bounds: NSRect) {
        screenBounds = bounds
        requestSettlementFrame()
    }
    #endif

    private func update(dt: TimeInterval) {
        frameCount += 1
        #if DEBUG
        PerfMonitor.shared.measure(.physicsUpdate, threshold: 16) {
            performUpdate(dt: dt)
        }
        #else
        performUpdate(dt: dt)
        #endif
    }

    private func performUpdate(dt: TimeInterval) {
        guard dt > 0 && dt < 0.1 else { return } // skip huge gaps
        guard !isDragging else { return } // OS handles position during drag
        needsSettlementFrame = false
        defer { reconcileFrameClock() }
        let previousPosition = position

        if applyPlacementAnimation() {
            checkCollisions()
            notifyPositionChangedIfNeeded(from: previousPosition)
            return
        }

        if applyReleaseGlide(dt: dt) {
            checkCollisions()
            notifyPositionChangedIfNeeded(from: previousPosition)
            return
        }

        // 1. Edge movement
        if let keyframes = currentMovement?.keyframes, !keyframes.isEmpty {
            // Keyframe mode: interpolate position directly
            let elapsed = now() - edgeStartTime
            var edgeTime: Double
            var loopAccX: Double = 0
            var loopAccY: Double = 0
            if isLoop && edgeDuration > 0 {
                let completedLoops = Int(elapsed / edgeDuration)
                edgeTime = elapsed.truncatingRemainder(dividingBy: edgeDuration)
                // Accumulate net displacement from completed loop cycles
                if completedLoops > 0 {
                    let sorted = keyframes.sorted { $0.t < $1.t }
                    loopAccX = Double(completedLoops) * (sorted.last!.x - sorted.first!.x)
                    loopAccY = Double(completedLoops) * (sorted.last!.y - sorted.first!.y)
                }
            } else {
                edgeTime = min(elapsed, edgeDuration)
            }
            if let point = interpolateKeyframes(keyframes, at: edgeTime) {
                let px = (point.x + loopAccX) * panelSize
                let py = (point.y + loopAccY) * panelSize
                let newX = edgeStartPosition.x + px
                let newY = edgeStartPosition.y - py
                position.x = newX
                position.y = newY
            }
        } else {
            // Velocity mode: existing behavior
            let edgeVelocity = computeEdgeVelocity()
            position.x += edgeVelocity.dx * dt
            position.y += edgeVelocity.dy * dt
        }

        // 2. Gravity (vertical, independent - only in velocity mode)
        let inKeyframeMode = currentMovement?.keyframes?.isEmpty == false
        if gravity > 0 && !isGrounded && !inKeyframeMode {
            velocity.dy -= gravity * dt
            position.y += velocity.dy * dt
        }

        // 3. Screen collision
        // In keyframe mode: detect collisions (fire triggers) but don't clamp position
        checkCollisions(clampPosition: !inKeyframeMode)

        // 4. Periodic status log
        let timestamp = now()
        #if DEBUG
        if Self.verbosePhysicsLogsEnabled {
            if timestamp - lastStatusLog > 5.0 {
                lastStatusLog = timestamp
                NSLog("[physics] pos=(%d,%d) grounded=%d ground=%d insets.bottom=%d panelSize=%d",
                      Int(position.x), Int(position.y), isGrounded ? 1 : 0,
                      Int(screenBounds.minY), Int(maskInsets.bottom), Int(panelSize))
            }
        }
        #endif

        // 5. Notify
        notifyPositionChangedIfNeeded(from: previousPosition)
    }

    private func notifyPositionChangedIfNeeded(from previousPosition: CGPoint) {
        let dx = position.x - previousPosition.x
        let dy = position.y - previousPosition.y
        guard dx * dx + dy * dy >= 0.25 else { return }
        onPositionChanged?(position)
    }

    private func applyPlacementAnimation() -> Bool {
        guard let animation = placementAnimation else { return false }
        let timestamp = now()
        let rawProgress = min(1.0, max(0.0, (timestamp - animation.startedAt) / animation.duration))
        let progress = rawProgress * rawProgress * (3 - 2 * rawProgress)
        position = CGPoint(
            x: animation.start.x + (animation.target.x - animation.start.x) * progress,
            y: animation.start.y + (animation.target.y - animation.start.y) * progress
        )
        if rawProgress >= 1 {
            position = animation.target
            placementAnimation = nil
            resetActiveMovementOrigin(now: timestamp)
        }
        return true
    }

    private func resetActiveMovementOrigin(now timestamp: CFTimeInterval? = nil) {
        edgeStartPosition = position
        edgeStartTime = timestamp ?? now()
        collisionsFiredThisEdge.removeAll()
        wasAtRight = false
        wasAtLeft = false
        wasAtTop = false
        wasBlocked = false
    }

    // MARK: - Release glide

    private func startReleaseGlide(_ releaseIntent: DragReleaseIntent) {
        guard case let .flick(direction, strength) = releaseIntent else {
            releaseGlide = nil
            return
        }

        let clampedStrength = min(1, max(0, strength))
        let distance = clampedStrength * releaseGlideMaxDistance
        guard distance > 0 else {
            releaseGlide = nil
            return
        }

        let directionMagnitude = direction.magnitude
        guard directionMagnitude > 0 else {
            releaseGlide = nil
            return
        }
        let normalizedDirection = CGVector(dx: direction.dx / directionMagnitude, dy: direction.dy / directionMagnitude)
        let rawTarget = CGPoint(
            x: position.x + normalizedDirection.dx * distance,
            y: position.y + normalizedDirection.dy * distance
        )
        let target = clampedVisiblePosition(rawTarget)
        releaseGlide = ReleaseGlide(start: position, target: target)
        #if DEBUG
        if Self.verbosePhysicsLogsEnabled {
            NSLog("[physics] release glide strength=%.2f distance=%d", clampedStrength, Int(distance))
        }
        #endif
    }

    private func applyReleaseGlide(dt: TimeInterval) -> Bool {
        guard var glide = releaseGlide else { return false }

        glide.elapsed += dt
        let rawProgress = min(1, max(0, glide.elapsed / releaseGlideDuration))
        let progress = 1 - pow(1 - rawProgress, 3)
        position = CGPoint(
            x: glide.start.x + (glide.target.x - glide.start.x) * progress,
            y: glide.start.y + (glide.target.y - glide.start.y) * progress
        )

        if rawProgress >= 1 {
            position = glide.target
            releaseGlide = nil
            resetActiveMovementOrigin()
        } else {
            releaseGlide = glide
        }
        return true
    }

    private func clampedVisiblePosition(_ point: CGPoint) -> CGPoint {
        guard screenBounds != .zero else { return point }
        let insets = maskInsets
        var clamped = point
        clamped.x = min(clamped.x, screenBounds.maxX - panelSize + insets.right)
        clamped.x = max(clamped.x, screenBounds.minX - insets.left)
        clamped.y = min(clamped.y, screenBounds.maxY - panelSize + insets.top)
        clamped.y = max(clamped.y, screenBounds.minY - insets.bottom)
        return clamped
    }

    // MARK: - Edge velocity with easing

    private func computeEdgeVelocity() -> CGVector {
        guard let movement = currentMovement else { return .zero }

        let vxEnd = movement.vx ?? 0
        let vyEnd = movement.vy ?? 0
        let vxStart = movement.vxFrom ?? 0
        let vyStart = movement.vyFrom ?? 0

        // No easing = constant speed at end value
        guard let easing = movement.easing, edgeDuration > 0 else {
            return CGVector(dx: vxEnd, dy: vyEnd)
        }

        // Compute progress through the edge
        let elapsed = now() - edgeStartTime
        var progress: Double
        if isLoop && edgeDuration > 0 {
            progress = (elapsed.truncatingRemainder(dividingBy: edgeDuration)) / edgeDuration
        } else {
            progress = min(1.0, elapsed / edgeDuration)
        }

        // Evaluate cubic bezier
        let (x1, y1, x2, y2) = easing.controlPoints
        let t = cubicBezierSolve(x1: x1, y1: y1, x2: x2, y2: y2, x: progress)

        // Interpolate between start and end values
        let dx = vxStart + (vxEnd - vxStart) * t
        let dy = vyStart + (vyEnd - vyStart) * t

        return CGVector(dx: dx, dy: dy)
    }

    // MARK: - Collision

    private var wasAtRight = false
    private var wasAtLeft = false
    private var wasAtTop = false
    private var wasBlocked = false

    private func checkCollisions(clampPosition: Bool = true) {
        let insets = maskInsets

        // Visible bounds within the panel
        let visibleMinX = position.x + insets.left
        let visibleMaxX = position.x + panelSize - insets.right
        let visibleMinY = position.y + insets.bottom
        let visibleMaxY = position.y + panelSize - insets.top

        // Ground
        let wasGrounded = isGrounded
        if visibleMinY <= screenBounds.minY {
            if clampPosition {
                let newY = screenBounds.minY - insets.bottom
                if !wasGrounded {
                    print("[masko-agent] Ground: pos.y=\(position.y) -> \(newY), screenBounds.minY=\(screenBounds.minY), insets.bottom=\(insets.bottom), panelSize=\(panelSize)")
                }
                position.y = newY
                if velocity.dy < 0 {
                    if bounce > 0 && abs(velocity.dy) > 5 {
                        velocity.dy = -velocity.dy * bounce
                    } else {
                        velocity.dy = 0
                    }
                }
            }
            isGrounded = true
            if !wasGrounded {
                onCollision?("hitGround")
            }
        } else {
            isGrounded = false
        }

        // isGrounded state input (not trigger - fires on every change)
        // Only fire isGrounded:false if mask insets are valid (avoids false falling on startup)
        if isGrounded != wasGrounded {
            if isGrounded {
                onCollision?("isGrounded:true")
            } else if maskInsetsValid {
                onCollision?("isGrounded:false")
            }
        }

        // Right (fire once on contact, not every frame)
        let atRight = visibleMaxX >= screenBounds.maxX
        if clampPosition && atRight {
            position.x = screenBounds.maxX - panelSize + insets.right
        }
        if atRight && !wasAtRight && maskInsetsValid && !collisionsFiredThisEdge.contains("hitRight") {
            collisionsFiredThisEdge.insert("hitRight")
            onCollision?("hitRight")
        }
        wasAtRight = atRight

        // Left (fire once on contact)
        let atLeft = visibleMinX <= screenBounds.minX
        if clampPosition && atLeft {
            position.x = screenBounds.minX - insets.left
        }
        if atLeft && !wasAtLeft && maskInsetsValid && !collisionsFiredThisEdge.contains("hitLeft") {
            collisionsFiredThisEdge.insert("hitLeft")
            onCollision?("hitLeft")
        }
        wasAtLeft = atLeft

        // Top (fire once on contact)
        let atTop = visibleMaxY >= screenBounds.maxY
        if clampPosition && atTop {
            position.y = screenBounds.maxY - panelSize + insets.top
        }
        if atTop && !wasAtTop && !collisionsFiredThisEdge.contains("hitTop") {
            collisionsFiredThisEdge.insert("hitTop")
            onCollision?("hitTop")
        }
        wasAtTop = atTop

        // Blocked detection (fire once)
        var blocked = false
        if let movement = currentMovement {
            var mvx = movement.vx ?? 0
            // For keyframe movement, derive direction from net displacement
            if mvx == 0, let kfs = movement.keyframes, kfs.count >= 2 {
                let sorted = kfs.sorted { $0.t < $1.t }
                mvx = sorted.last!.x - sorted.first!.x
            }
            if (mvx > 0 && atRight) || (mvx < 0 && atLeft) {
                blocked = true
            }
        }
        if blocked && !wasBlocked && maskInsetsValid {
            onCollision?("blocked")
        }
        wasBlocked = blocked
    }

    // MARK: - Frame clock policy

    private func requestSettlementFrame() {
        needsSettlementFrame = true
        reconcileFrameClock()
    }

    private func reconcileFrameClock() {
        let reasons = resolvedActivityReasons()
        activeReasons = reasons

        guard !reasons.isEmpty else {
            stopFrameClock(reasons: reasons)
            return
        }
        guard !frameClock.isRunning else { return }

        frameClock.start()
        guard frameClock.isRunning else { return }
        clockStartCount += 1
        emitClockTransition(name: "frame_clock_started", reasons: reasons)
    }

    private func stopFrameClock(reasons: [PhysicsActivityReason]) {
        activeReasons = reasons
        guard frameClock.isRunning else { return }
        frameClock.stop()
        clockStopCount += 1
        emitClockTransition(name: "frame_clock_stopped", reasons: reasons)
    }

    private func resolvedActivityReasons() -> [PhysicsActivityReason] {
        guard isStarted, !isStopped, !isDragging else { return [] }

        return PhysicsActivityReason.allCases.filter { reason in
            switch reason {
            case .settlement:
                return needsSettlementFrame
            case .placementAnimation:
                return placementAnimation != nil
            case .releaseGlide:
                return releaseGlide != nil
            case .edgeMovement:
                return edgeMovementNeedsFrames
            case .gravity:
                return gravity > 0 && !isGrounded && !isInKeyframeMode
            }
        }
    }

    private var edgeMovementNeedsFrames: Bool {
        guard let movement = currentMovement else { return false }
        if let keyframes = movement.keyframes, keyframes.count >= 2 {
            return true
        }
        return [movement.vx, movement.vy, movement.vxFrom, movement.vyFrom]
            .compactMap { $0 }
            .contains { abs($0) > .ulpOfOne }
    }

    private var isInKeyframeMode: Bool {
        currentMovement?.keyframes?.isEmpty == false
    }

    private func emitClockTransition(
        name: String,
        reasons: [PhysicsActivityReason]
    ) {
        let reasonNames = reasons.map(\.rawValue)
        MaskoDeveloperTimeline.shared.emit(
            .mascotPhysicsEvent,
            source: "mascot-physics",
            level: .detail,
            details: [
                "name": .string(name),
                "reasons": .strings(reasonNames),
                "start_count": .int(clockStartCount),
                "stop_count": .int(clockStopCount),
                "frame_count": .int(frameCount)
            ]
        )
        #if DEBUG
        if Self.verbosePhysicsLogsEnabled {
            NSLog(
                "[physics] %@ reasons=%@ starts=%d stops=%d frames=%d",
                name,
                reasonNames.joined(separator: ","),
                clockStartCount,
                clockStopCount,
                frameCount
            )
        }
        #endif
    }

    // MARK: - Keyframe Interpolation

    private func interpolateKeyframes(_ keyframes: [MovementKeyframe], at time: Double) -> CGPoint? {
        guard keyframes.count >= 2 else { return nil }
        let sorted = keyframes.sorted { $0.t < $1.t }

        // Clamp time
        if time <= sorted[0].t { return CGPoint(x: sorted[0].x, y: sorted[0].y) }
        if time >= sorted.last!.t { return CGPoint(x: sorted.last!.x, y: sorted.last!.y) }

        // Find segment
        for i in 0..<sorted.count - 1 {
            if time >= sorted[i].t && time <= sorted[i + 1].t {
                let segDuration = sorted[i + 1].t - sorted[i].t
                guard segDuration > 0 else { continue }
                let localT = (time - sorted[i].t) / segDuration
                let eased = sorted[i + 1].smooth ? smoothstep(localT) : localT
                let x = sorted[i].x + (sorted[i + 1].x - sorted[i].x) * eased
                let y = sorted[i].y + (sorted[i + 1].y - sorted[i].y) * eased
                return CGPoint(x: x, y: y)
            }
        }
        return nil
    }

    private func smoothstep(_ t: Double) -> Double {
        return t * t * (3 - 2 * t)
    }

    // MARK: - Cubic Bezier Solver

    private func cubicBezierSolve(x1: Double, y1: Double, x2: Double, y2: Double, x: Double) -> Double {
        // Newton-Raphson to find t for given x, then evaluate y
        var t = x // initial guess
        for _ in 0..<8 {
            let cx = 3.0 * x1
            let bx = 3.0 * (x2 - x1) - cx
            let ax = 1.0 - cx - bx

            let currentX = ((ax * t + bx) * t + cx) * t
            let dx = (3.0 * ax * t + 2.0 * bx) * t + cx
            guard abs(dx) > 1e-6 else { break }
            t -= (currentX - x) / dx
            t = max(0, min(1, t))
        }

        let cy = 3.0 * y1
        let by = 3.0 * (y2 - y1) - cy
        let ay = 1.0 - cy - by
        return ((ay * t + by) * t + cy) * t
    }

}

private struct PlacementAnimation {
    let start: CGPoint
    let target: CGPoint
    let startedAt: CFTimeInterval
    let duration: TimeInterval
}
