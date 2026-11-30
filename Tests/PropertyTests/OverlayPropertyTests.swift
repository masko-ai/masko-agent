import AppKit
import Foundation
import XCTest
@testable import masko

/// Rules of the mascot window: where it starts, what is clickable, saved
/// positions, resize, auto-hide, the overlay switch and the physics clock.
@MainActor
final class OverlayPropertyTests: PropertySuite {
    private func freshDefaults() -> (UserDefaults, String) {
        let name = "overlay-property-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    // OVERLAY-01 (masko-desktop drag snap-back history): every release was clamped into a stale main-screen bounds snapshot.
    func testEveryDragEndAndPlacementReadsThePanelsScreenAgain() {
        enum Step { case dragEnd(x: Int, y: Int), place(x: Int, y: Int), setPosition(x: Int, y: Int) }
        forAll(runs: 200, generate: { g in
            g.array(1...10) { g -> Step in
                let x = g.int(-3_000...3_000), y = g.int(-1_500...1_500)
                switch g.int(0..<3) {
                case 0: return .dragEnd(x: x, y: y)
                case 1: return .place(x: x, y: y)
                default: return .setPosition(x: x, y: y)
                }
            }
        }) { steps in
            let engine = PhysicsEngine(frameClock: PropertyFrameClock())
            var resolverCalls = 0
            engine.screenResolver = {
                resolverCalls += 1
                return nil
            }
            engine.configure(physics: nil, panelSize: 120)
            engine.start(at: .zero)
            for step in steps {
                let refreshes = engine.screenBoundsRefreshCount
                let reads = resolverCalls
                switch step {
                case let .dragEnd(x, y):
                    engine.beginDrag()
                    engine.endDrag(at: CGPoint(x: x, y: y))
                    try expectEqual(engine.position, CGPoint(x: x, y: y), "a release moved the mascot before physics ran")
                case let .place(x, y):
                    engine.place(at: CGPoint(x: x, y: y), animated: false)
                case .setPosition:
                    continue
                }
                try expectEqual(engine.screenBoundsRefreshCount, refreshes + 1, "bounds not refreshed after \(step)")
                try expectEqual(resolverCalls, reads + 1, "the panel's own screen was not asked after \(step)")
            }
        }
    }

    // OVERLAY-02 (masko-desktop hit region history): the click region was stored in pixels and shrank to a sliver after a resize.
    nonisolated func testTheHitRegionScalesWithThePanelAndASliverMeansTheWholePanel() {
        forAll(runs: 500, generate: { g in
            (insets: NormalizedMaskInsets(top: Double(g.int(0...95)) / 100, bottom: Double(g.int(0...95)) / 100,
                                          left: Double(g.int(0...95)) / 100, right: Double(g.int(0...95)) / 100),
             valid: g.bool(0.85),
             size: CGSize(width: Double(g.int(40...800)), height: Double(g.int(40...800))),
             point: CGPoint(x: Double(g.int(0...1000)) / 1000, y: Double(g.int(0...1000)) / 1000))
        }) { input in
            let region = MascotPanelHitTestRegion(insets: input.insets, isValid: input.valid)
            let width = 1 - input.insets.left - input.insets.right
            let height = 1 - input.insets.top - input.insets.bottom
            let usable = input.valid && width >= 0.12 && height >= 0.12
            try expectEqual(region.isValid, usable, "validity of \(input.insets)")
            let point = CGPoint(x: input.point.x * input.size.width, y: input.point.y * input.size.height)
            let rect = NSRect(
                x: input.insets.left * input.size.width, y: input.insets.bottom * input.size.height,
                width: width * input.size.width, height: height * input.size.height
            )
            let expected = usable ? (point.x >= rect.minX - 1e-9 && point.x <= rect.maxX + 1e-9 && point.y >= rect.minY - 1e-9 && point.y <= rect.maxY + 1e-9) : true
            try expectEqual(region.contains(point, in: input.size), expected, "\(point) in \(rect) for size \(input.size)")
        }
        // A slim but tall mask stays a real mask.
        XCTAssertTrue(MascotPanelHitTestRegion(insets: NormalizedMaskInsets(top: 0.05, bottom: 0.05, left: 0.44, right: 0.44), isValid: true).isValid)
    }

    // OVERLAY-03 (masko-desktop saved origin history): an origin at zero or below was read as not saved.
    func testASavedOriginRoundTripsAndPresenceAloneMeansSaved() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = MascotOverlayPreferences(defaults: defaults)
        forAll(runs: 300, generate: { g in
            (point: CGPoint(x: Double(g.pick([0, g.int(-4_000...4_000)])), y: Double(g.pick([0, g.int(-2_000...2_000)]))),
             screens: g.array(1...3) { g in NSRect(x: Double(g.int(-3_000...3_000)), y: Double(g.int(-1_500...1_500)), width: 1_440, height: 900) },
             saved: g.bool(0.8))
        }) { input in
            defaults.removeObject(forKey: "overlay_x")
            defaults.removeObject(forKey: "overlay_y")
            try expect(!preferences.hasSavedOrigin, "an origin counted as saved before any save")
            if input.saved { preferences.saveOrigin(input.point) }
            try expectEqual(preferences.hasSavedOrigin, input.saved, "saved flag")
            if input.saved { try expectEqual(preferences.savedOrigin, input.point, "restored origin") }
            let screens = input.screens.map { MascotOverlayStartupPolicy.ScreenFrame(frame: $0, visibleFrame: $0.insetBy(dx: 0, dy: 20)) }
            let main = NSRect(x: 0, y: 0, width: 100, height: 100)
            let chosen = MascotOverlayStartupPolicy.visibleFrame(
                containing: input.saved ? input.point : nil, screens: screens, mainVisibleFrame: main
            )
            let holder = input.saved ? screens.first { $0.frame.contains(input.point) } : nil
            try expectEqual(chosen, holder?.visibleFrame ?? main, "screen chosen for \(input.point)")
        }
    }

    // OVERLAY-04 (masko-desktop position save history): the position was written on every physics frame.
    func testPhysicsFramesThatChangeNothingCauseNoWriteAndNoHUDMove() {
        let panel = OverlayPanel(contentRect: NSRect(x: 10, y: 20, width: 120, height: 120))
        defer { panel.close() }
        var saves = 0
        var huds = 0
        let coordinator = MascotOverlayMovementCoordinator(
            panel: { panel }, currentSizePixels: { 120 }, savePosition: { saves += 1 }, scheduleHUDReposition: { huds += 1 }
        )
        forAll(runs: 200, generate: { g in
            g.array(1...20) { g in g.bool(0.5) ? nil : CGPoint(x: Double(g.int(0...4)) * 10 + Double(g.int(0...2)) / 4, y: Double(g.int(0...4)) * 10) }
        }) { frames in
            panel.setFrameOrigin(NSPoint(x: 10, y: 20))
            var origin = panel.frame.origin
            for frame in frames {
                let position = frame ?? origin
                let before = huds
                coordinator.applyPhysicsPosition(position)
                let aligned = CGPoint(x: position.x.rounded(), y: position.y.rounded())
                let moved = aligned != origin
                try expectEqual(huds - before, moved ? 1 : 0, "HUD moves for a frame at \(position) from \(origin)")
                try expectEqual(panel.frame.origin, aligned, "panel origin")
                origin = aligned
            }
            try expectEqual(saves, 0, "a physics frame wrote the position")
        }
    }

    // OVERLAY-06 (masko-desktop resize handle history): the handle was not clickable when the mask left its corner out, and the size left its limits.
    func testTheResizeHandleIsAlwaysClickableAndTheSizeStaysInItsLimits() {
        let panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300))
        defer { panel.close() }
        forAll(runs: 300, generate: { g in
            (enabled: g.bool(), insets: NormalizedMaskInsets(top: Double(g.int(0...40)) / 100, bottom: Double(g.int(20...40)) / 100,
                                                            left: Double(g.int(0...40)) / 100, right: Double(g.int(20...40)) / 100),
             point: CGPoint(x: 300 - Double(g.int(0...44)), y: Double(g.int(0...44))),
             start: g.int(50...720), dx: Double(g.int(-2_000...2_000)), dy: Double(g.int(-2_000...2_000)))
        }) { input in
            panel.setResizeHandleHitTestingEnabled(input.enabled)
            panel.updateMascotHitTestRegion(MascotPanelHitTestRegion(insets: input.insets, isValid: true))
            if input.enabled {
                try expect(panel.containsInteractiveMascotPoint(input.point), "the handle at \(input.point) passed clicks through")
            }
            let pixels = MascotResizeDrag.pixels(startSize: input.start, startPoint: .zero, currentPoint: NSPoint(x: input.dx, y: input.dy))
            try expect((OverlaySize.minimumCustomPixels...OverlaySize.maximumCustomPixels).contains(pixels), "size \(pixels) out of limits")
        }
        panel.setResizeHandleHitTestingEnabled(false)
    }

    // OVERLAY-07 (masko-desktop resize mode history): resize mode saved as on by an old build came back on at launch.
    func testResizeModeStartsOffAndIsNeverSaved() {
        forAll(runs: 200, generate: { g in
            (stored: g.array(0...3) { g in g.pick(["overlay_resize_mode", "resize_mode", "overlay_resize_mode_enabled", "isResizeModeEnabled"]) },
             toggles: g.array(0...6) { g in g.bool() })
        }) { input in
            let (defaults, name) = self.freshDefaults()
            defer { defaults.removePersistentDomain(forName: name) }
            for key in input.stored {
                defaults.set(true, forKey: key)
                UserDefaults.app.set(true, forKey: key)
            }
            defer { input.stored.forEach { UserDefaults.app.removeObject(forKey: $0) } }
            let state = MascotOverlayResizeState(preferences: MascotOverlayPreferences(defaults: defaults))
            try expect(!state.isResizeModeEnabled, "resize mode started on with \(input.stored)")
            let before = Set(defaults.dictionaryRepresentation().keys)
            for on in input.toggles {
                on ? state.startResizeMode() : state.stopResizeMode()
                try expectEqual(state.isResizeModeEnabled, on, "resize mode after a toggle")
            }
            try expectEqual(Set(defaults.dictionaryRepresentation().keys), before, "a toggle saved something")
        }
    }

    // OVERLAY-08 (masko-desktop auto-hide history): idle auto-hide hid the whole mascot and it could not come back.
    func testAutoHideOnlyMovesTheStatsPillAndWorkBringsItBack() {
        forAll(runs: 300, generate: { g in g.array(1...14) { g in g.int(0..<4) } }) { steps in
            let display = MascotOverlayDisplayState(visibleScreenFrames: { [] })
            var pending: (@MainActor () -> Void)?
            let autoHide = MascotStatsAutoHide(
                displayState: display, isOverlayActive: { true },
                timerFactory: { _, fire in
                    pending = fire
                    return PropertyAutoHideTimer { pending = nil }
                },
                animationRunner: { _, animations, completion in
                    animations()
                    completion?()
                }
            )
            var hidden = false
            for step in steps {
                switch step {
                case 0:
                    autoHide.refresh(isWorking: true, delay: 15)
                    hidden = false
                case 1:
                    autoHide.refresh(isWorking: false, delay: 15)
                case 2:
                    if let fire = pending {
                        pending = nil
                        fire()
                        hidden = true
                    }
                default:
                    autoHide.reset()
                    hidden = false
                    pending = nil
                }
                try expectEqual(display.isStatsAutoHidden, hidden, "stats pill hidden after \(steps)")
                try expectEqual(display.statsAutoHideOpacity, hidden ? 0 : 1, "stats pill opacity after \(steps)")
                try expectEqual(display.isFacingMirrored, false, "auto-hide touched the mascot")
            }
        }
    }

    // OVERLAY-09 (masko-desktop screen layout history): after a display change the saved origin was off every screen.
    nonisolated func testTheStartingRectangleIsOnTheScreenWithASideWithinLimits() {
        forAll(runs: 500, generate: { g in
            (origin: CGPoint(x: Double(g.int(-20_000...20_000)), y: Double(g.int(-20_000...20_000))),
             side: g.pick([0, -10, g.int(1...3_000)]),
             screen: g.bool(0.1) ? NSRect.zero : NSRect(x: Double(g.int(-3_000...3_000)), y: Double(g.int(-1_500...1_500)),
                                                        width: Double(g.int(200...3_000)), height: Double(g.int(200...2_000))))
        }) { input in
            let rect = MascotOverlayStartupPolicy.clampedRect(origin: input.origin, side: CGFloat(input.side), screenFrame: input.screen)
            let screen = input.screen.width > 0 ? input.screen : NSRect(x: 0, y: 0, width: rect.width, height: rect.height)
            try expect(screen.contains(rect) || input.screen == .zero, "\(rect) leaves the screen \(input.screen)")
            try expect(rect.width >= MascotOverlayStartupPolicy.minMascotSide, "side \(rect.width) under the minimum")
            try expect(input.screen == .zero || rect.width <= min(input.screen.width, input.screen.height), "side larger than the screen")
            try expectEqual(rect.width, rect.height, "the mascot is not square")
        }
    }

    // OVERLAY-10 (masko-desktop overlay switch history): turning the mascot off was not saved, so panels came back after a relaunch.
    func testADisabledMascotStaysHiddenAcrossRestartsUntilEnabled() {
        forAll(runs: 200, generate: { g in g.array(1...10) { g in g.int(0..<4) } }) { steps in
            let (defaults, name) = self.freshDefaults()
            defer { defaults.removePersistentDomain(forName: name) }
            let preferences = MascotOverlayPreferences(defaults: defaults)
            preferences.isOverlayEnabled = true
            preferences.overlayConfigData = try JSONEncoder().encode(MascotFixtures.config(name: "Ko"))
            var host = PropertyModeHost()
            var coordinator = MascotOverlayModeLifecycleCoordinator(host: host, preferences: preferences)
            var enabled = true
            for step in steps {
                host.shown = 0
                switch step {
                case 0:
                    coordinator.disableOverlay()
                    enabled = false
                    try expect(host.teardowns > 0 && host.enabledCalls.last == false, "disable left a panel up")
                case 1:
                    coordinator.enableOverlay()
                    enabled = true
                case 2:
                    // A relaunch: new objects on the same saved preferences.
                    host = PropertyModeHost()
                    coordinator = MascotOverlayModeLifecycleCoordinator(host: host, preferences: MascotOverlayPreferences(defaults: defaults))
                default:
                    coordinator.restoreIfNeeded()
                    try expectEqual(host.shown, enabled ? 1 : 0, "panels shown by a restore while enabled=\(enabled)")
                }
                try expectEqual(MascotOverlayPreferences(defaults: defaults).isOverlayEnabled, enabled, "saved mode after \(steps)")
            }
        }
    }

    // OVERLAY-11 (masko-desktop preference default history): defaults were registered too late, so new users read the overlay as off.
    func testEveryRegisteredPreferenceReadsItsDefaultUntilWritten() {
        let registered: [String: Bool] = [
            "overlay_enabled": true, "analytics_enabled": true,
            "mascotHapticsEnabled": true, "mascotContinuousGrabHapticsEnabled": false,
        ]
        defer { registered.keys.forEach { UserDefaults.app.removeObject(forKey: $0) } }
        forAll(runs: 200, generate: { g in g.array(1...8) { g in (key: g.pick(Array(registered.keys).sorted()), write: g.optional(0.5) { $0.bool() }) } }) { steps in
            registered.keys.forEach { UserDefaults.app.removeObject(forKey: $0) }
            var written: [String: Bool] = [:]
            for step in steps {
                if let value = step.write {
                    UserDefaults.app.set(value, forKey: step.key)
                    written[step.key] = value
                } else {
                    UserDefaults.app.removeObject(forKey: step.key)
                    written[step.key] = nil
                }
                for (key, value) in registered {
                    try expectEqual(UserDefaults.app.bool(forKey: key), written[key] ?? value, "\(key) after \(steps)")
                }
                if UserDefaults.app.string(forKey: "auth_user_id") == nil {
                    try expectEqual(MascotOverlayPreferences().isOverlayEnabled, written["overlay_enabled"] ?? true, "overlay switch read")
                }
            }
        }
    }

    // OVERLAY-12 (masko-desktop physics clock history): a still mascot kept the clock running, or a sleeping clock missed a placement.
    func testThePhysicsClockSleepsWhenStillAndWakesForEveryPlacementOrMotion() {
        enum Step { case frame, place, drag, setPosition, motion, videoOnly, clear }
        forAll(runs: 300, generate: { g in
            g.array(1...16) { g in g.pick([Step.frame, .frame, .frame, .place, .drag, .setPosition, .motion, .videoOnly, .clear]) }
        }) { steps in
            let clock = PropertyFrameClock()
            let engine = PhysicsEngine(frameClock: clock)
            engine.configure(physics: nil, panelSize: 100)
            engine.setScreenBoundsForTesting(NSRect(x: 0, y: 0, width: 2_000, height: 1_200))
            engine.start(at: CGPoint(x: 500, y: 0))
            var moving = false
            for step in steps {
                let wasRunning = clock.isRunning
                switch step {
                case .frame:
                    clock.fire(dt: 1.0 / 60)
                    if !moving { try expect(!clock.isRunning, "a still mascot kept the clock after a frame") }
                    continue
                case .place: engine.place(at: CGPoint(x: 400, y: 0), animated: false)
                case .drag:
                    engine.beginDrag()
                    try expect(!clock.isRunning, "the clock ran during a drag")
                    engine.endDrag(at: CGPoint(x: 300, y: 0))
                case .setPosition: engine.setPosition(CGPoint(x: 350, y: 0))
                case .motion:
                    engine.setEdgeMovement(EdgeMovement(vx: 0.5), duration: 2, isLoop: true)
                    moving = true
                case .videoOnly:
                    engine.setEdgeMovement(nil, duration: 2, isLoop: true)
                    moving = false
                    if !wasRunning { try expect(!clock.isRunning, "a video-only edge woke the clock") }
                    continue
                case .clear:
                    engine.clearMovement()
                    moving = false
                    continue
                }
                try expect(clock.isRunning, "the clock slept through \(step)")
            }
        }
    }
}

@MainActor
final class PropertyFrameClock: PhysicsFrameClock {
    var onFrame: ((TimeInterval) -> Void)?
    private(set) var isRunning = false
    private var isInvalidated = false

    func start() { if !isInvalidated { isRunning = true } }
    func stop() { isRunning = false }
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

@MainActor
private final class PropertyAutoHideTimer: MascotAutoHideTimer {
    private let onInvalidate: () -> Void
    init(_ onInvalidate: @escaping () -> Void) { self.onInvalidate = onInvalidate }
    func invalidate() { onInvalidate() }
}

@MainActor
private final class PropertyModeHost: MascotOverlayModeLifecycleHost {
    var isAnySessionWorkingForModeRestore = false
    var enabledCalls: [Bool] = []
    var teardowns = 0
    var shown = 0

    func setMascotOverlayEnabledForModeLifecycle(_ enabled: Bool) { enabledCalls.append(enabled) }
    func cancelSnoozeForModeLifecycle() {}
    func persistCurrentMascotOriginForModeSwitch() {}
    func teardownMascotForModeSwitch(clearConfig: Bool) { teardowns += 1 }
    func showConfigOverlayForModeLifecycle(_ config: MaskoAnimationConfig) { shown += 1 }
    func updateAutoHideAfterModeRestore(isWorking: Bool) {}
    func restoreSnoozedOverlayForModeLifecycle(config: MaskoAnimationConfig?) -> Bool { false }
}
