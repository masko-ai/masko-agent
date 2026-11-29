import AppKit
import CoreGraphics

/// Watches user activity on the HID bus. Emits two paired states:
///
/// - `activity::isIdle` / `activity::wentIdle` / `activity::cameBack`
///   Idle threshold: 5 min of no keyboard or mouse event
/// - `activity::typing` / `activity::startedTyping` / `activity::stoppedTyping`
///   Typing threshold: event within the last 2 s
///
/// `CGEventSource.secondsSinceLastEventType` is a query against the
/// shared HID idle counter — no Input Monitoring / Accessibility prompt.
/// Polls every 2 s, cost ≈ 1 µs per call.
@MainActor
final class IdleActivityObserver: EnvironmentObserver {
    var onInputChanged: ((String, ConditionValue) -> Void)?

    private let idleThreshold: CFTimeInterval = 300
    private let typingThreshold: CFTimeInterval = 2
    private let pollInterval: TimeInterval = 2

    private var timer: Timer?
    private var lastIsIdle: Bool?
    private var lastIsTyping: Bool?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        let anyEvent = CGEventType(rawValue: ~0)!
        let idleSec = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyEvent)

        emitPaired(
            state: "activity::isIdle",
            entered: "activity::wentIdle",
            exited: "activity::cameBack",
            value: idleSec > idleThreshold,
            last: &lastIsIdle
        )
        emitPaired(
            state: "activity::typing",
            entered: "activity::startedTyping",
            exited: "activity::stoppedTyping",
            value: idleSec < typingThreshold,
            last: &lastIsTyping
        )
    }
}
