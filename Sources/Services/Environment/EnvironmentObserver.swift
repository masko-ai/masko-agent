import Foundation

/// Shared contract for environment observers. Each observer exposes a
/// callback `onInputChanged` and a lifecycle `start()` / `stop()` that
/// `EnvironmentMonitor` calls uniformly on all observers. The protocol
/// provides empty default implementations so interaction-style observers
/// (e.g. `MascotInteractionObserver`) that don't need a start hook can
/// opt out of implementing it without adding stubs.
@MainActor
protocol EnvironmentObserver: AnyObject {
    var onInputChanged: ((String, ConditionValue) -> Void)? { get set }

    /// Begin watching the environment. Called once by `EnvironmentMonitor`.
    /// Observers that have nothing to start (e.g. interaction observers
    /// driven entirely by external events) can omit this method — the
    /// default is a no-op.
    func start()

    /// Invalidate timers, remove OS observers, release any listener
    /// blocks. Must be idempotent — called on `NSApplication.willTerminate`
    /// and potentially again on sign-out cycles. Default is a no-op.
    func stop()
}

extension EnvironmentObserver {
    func start() {}
    func stop() {}
}

extension EnvironmentObserver {
    /// Fire a single input change.
    func emit(_ name: String, _ value: ConditionValue) {
        onInputChanged?(name, value)
    }

    /// Emit a bool state as three inputs:
    ///
    /// 1. **State** — `state` is emitted on every call, carrying the
    ///    current `value`. Canvas edges reference this for "while X is
    ///    true, show pose Y" loops.
    /// 2. **Rising edge trigger** — `entered` fires as `.bool(true)` when
    ///    `value` flips false → true, then auto-resets to `.bool(false)`
    ///    after 2 s. Canvas edges use this for "play the transition
    ///    animation once when X just became true."
    /// 3. **Falling edge trigger** — `exited` fires as `.bool(true)` on
    ///    true → false transitions, also auto-resetting.
    ///
    /// First call (when `last` is nil) emits the state but suppresses the
    /// edge trigger — observers shouldn't fire "cameOnline" on every
    /// launch just because the initial value is `true`.
    ///
    /// Usage:
    /// ```
    /// emitPaired(
    ///     state: "activity::isIdle",
    ///     entered: "activity::wentIdle",
    ///     exited: "activity::cameBack",
    ///     value: idleSec > 300,
    ///     last: &lastIsIdle
    /// )
    /// ```
    func emitPaired(
        state: String,
        entered: String,
        exited: String,
        value: Bool,
        last: inout Bool?
    ) {
        let previous = last
        last = value
        emit(state, .bool(value))
        guard let previous, previous != value else { return }
        emitPulse(value ? entered : exited)
    }

    /// Fire a one-off trigger: `name` turns true now and back to false after
    /// `seconds`, so a canvas edge waiting on it plays once and the graph can
    /// settle. Returns at once; the reset runs on its own task.
    func emitPulse(_ name: String, seconds: Double = 2) {
        emit(name, .bool(true))
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            self?.emit(name, .bool(false))
        }
    }
}
