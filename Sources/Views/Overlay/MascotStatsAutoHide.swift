import AppKit
import Foundation

@MainActor
protocol MascotAutoHideTimer: AnyObject {
    func invalidate()
}

extension Timer: MascotAutoHideTimer {}

/// Fades the idle stats pill away after a delay with no working session and
/// brings it back when a session starts working.
///
/// Only the stats pill auto-hides. The mascot itself never does (it leaves
/// the desk only on pause, snooze or close), and the permission panel stays
/// because it waits for an answer. The pill is drawn inside the overlay host
/// panel, so this drives `MascotOverlayDisplayState` and no window.
@MainActor
final class MascotStatsAutoHide {
    typealias TimerFactory = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> any MascotAutoHideTimer
    typealias AnimationRunner = @MainActor (
        TimeInterval,
        @escaping @MainActor () -> Void,
        (@MainActor () -> Void)?
    ) -> Void

    private let displayState: MascotOverlayDisplayState
    private let isOverlayActive: () -> Bool
    private let timerFactory: TimerFactory
    private let animationRunner: AnimationRunner
    private var timer: (any MascotAutoHideTimer)?

    private(set) var isAutoHidden = false

    init(
        displayState: MascotOverlayDisplayState,
        isOverlayActive: @escaping () -> Bool,
        timerFactory: @escaping TimerFactory = MascotStatsAutoHide.defaultTimerFactory,
        animationRunner: @escaping AnimationRunner = MascotStatsAutoHide.defaultAnimationRunner
    ) {
        self.displayState = displayState
        self.isOverlayActive = isOverlayActive
        self.timerFactory = timerFactory
        self.animationRunner = animationRunner
    }

    func refresh(isWorking: Bool, delay: TimeInterval) {
        // A pill hidden before the mascot left must still be able to come back.
        guard isOverlayActive() || isAutoHidden else { return }

        if isWorking {
            cancelTimer()
            show()
        } else if !isAutoHidden && timer == nil {
            timer = timerFactory(delay) { [weak self] in
                self?.timer = nil
                self?.hide()
            }
        }
    }

    func reset() {
        cancelTimer()
        isAutoHidden = false
        displayState.resetStatsAutoHide()
    }

    private func hide() {
        guard isOverlayActive(), !isAutoHidden else { return }
        isAutoHidden = true

        animationRunner(0.6, { [weak self] in
            self?.displayState.fadeOutStatsForAutoHide()
        }, { [weak self] in
            // A session may have started during the fade.
            guard let self, self.isAutoHidden else { return }
            self.displayState.orderOutStatsForAutoHide()
            print("[masko-agent] Auto-hidden (no active sessions)")
        })
    }

    private func show() {
        guard isAutoHidden else { return }
        isAutoHidden = false

        displayState.prepareStatsForAutoHideRestore()
        animationRunner(0.4, { [weak self] in
            self?.displayState.fadeInStatsFromAutoHide()
        }, nil)

        print("[masko-agent] Auto-shown (session detected)")
    }

    private func cancelTimer() {
        timer?.invalidate()
        timer = nil
    }

    private static func defaultTimerFactory(
        delay: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> any MascotAutoHideTimer {
        Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
            Task { @MainActor in
                action()
            }
        }
    }

    private static func defaultAnimationRunner(
        duration: TimeInterval,
        animations: @escaping @MainActor () -> Void,
        completion: (@MainActor () -> Void)?
    ) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animations()
        } completionHandler: {
            guard let completion else { return }
            Task { @MainActor in
                completion()
            }
        }
    }
}
