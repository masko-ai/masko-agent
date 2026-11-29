import AppKit
import Foundation

/// Watches session lifecycle: screen lock/unlock, display/system sleep,
/// space changes. Fully event-driven via NSWorkspace and
/// DistributedNotificationCenter. Zero CPU cost when idle.
///
/// Paired states (state + rising + falling edge triggers):
///   - `session::screenLocked`    / `session::justLocked`        / `session::justUnlocked`
///   - `session::displayAsleep`   / `session::displayWentAsleep` / `session::displayWokeUp`
///   - `session::systemAsleep`    / `session::systemWentAsleep`  / `session::systemWokeUp`
///
/// Pure triggers (no persistent state):
///   - `session::activeSpaceDidChange` (2 s auto-reset)
///
/// Screen lock uses the private `com.apple.screenIsLocked` distributed
/// notification — stable since 10.13, needs no permission.
@MainActor
final class SessionObserver: EnvironmentObserver {
    var onInputChanged: ((String, ConditionValue) -> Void)?

    private var observers: [NSObjectProtocol] = []
    private var lastScreenLocked: Bool?
    private var lastDisplayAsleep: Bool?
    private var lastSystemAsleep: Bool?

    func start() {
        let nc = NSWorkspace.shared.notificationCenter
        let dnc = DistributedNotificationCenter.default()

        // Screen lock / unlock
        observers.append(dnc.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.emitScreenLocked(true) }
        })
        observers.append(dnc.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.emitScreenLocked(false) }
        })

        // Display sleep/wake
        observers.append(nc.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.emitDisplayAsleep(true) }
        })
        observers.append(nc.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.emitDisplayAsleep(false) }
        })

        // System sleep/wake
        observers.append(nc.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.emitSystemAsleep(true) }
        })
        observers.append(nc.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.emitSystemAsleep(false) }
        })

        // Active space change — burst trigger only, no paired state
        observers.append(nc.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.emitPulse("session::activeSpaceDidChange") }
        })

        // Initial values — emit false for all three states (app launched
        // with an active session) without firing edge triggers.
        emitScreenLocked(false)
        emitDisplayAsleep(false)
        emitSystemAsleep(false)
        emit("session::activeSpaceDidChange", .bool(false))
    }

    func stop() {
        let nc = NSWorkspace.shared.notificationCenter
        let dnc = DistributedNotificationCenter.default()
        for o in observers {
            nc.removeObserver(o)
            dnc.removeObserver(o)
        }
        observers.removeAll()
    }

    private func emitScreenLocked(_ value: Bool) {
        AnalyticsService.shared.setScreenLocked(value)
        emitPaired(
            state: "session::screenLocked",
            entered: "session::justLocked",
            exited: "session::justUnlocked",
            value: value, last: &lastScreenLocked
        )
    }

    private func emitDisplayAsleep(_ value: Bool) {
        AnalyticsService.shared.setDisplayAsleep(value)
        emitPaired(
            state: "session::displayAsleep",
            entered: "session::displayWentAsleep",
            exited: "session::displayWokeUp",
            value: value, last: &lastDisplayAsleep
        )
    }

    private func emitSystemAsleep(_ value: Bool) {
        AnalyticsService.shared.setSystemAsleep(value)
        emitPaired(
            state: "session::systemAsleep",
            entered: "session::systemWentAsleep",
            exited: "session::systemWokeUp",
            value: value, last: &lastSystemAsleep
        )
    }
}
