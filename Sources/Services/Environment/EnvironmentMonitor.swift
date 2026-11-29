import AppKit
import Foundation

/// Orchestrator for all local environment observers.
///
/// Each observer is a small class that watches one class of macOS inputs
/// (idle time, battery, network, time, etc.) and emits
/// `(name, ConditionValue)` pairs through a shared callback. This class owns them all, starts/stops
/// them as a unit, and forwards every emission to `onInputChanged`.
///
/// AppStore wires `onInputChanged` to `EventBus.publish(MascotInput)` as
/// raw mascot inputs.
///
/// Every input is permissionless.
@MainActor
final class EnvironmentMonitor {
    /// Fires whenever any observer produces a new input value.
    /// `AppStore.start()` wires this to `EventBus.publish(MascotInput)`.
    var onInputChanged: ((String, ConditionValue) -> Void)?

    // MARK: - Observers (one per input group)
    //
    // Everything that produces state-machine inputs lives here. New observers
    // drop into the `observers` array below and inherit start()/stop()
    // lifecycle + onInputChanged wiring for free. The MascotInteractionObserver
    // is exposed publicly because OverlayManager needs to set its
    // `originProvider` and thread it into the SwiftUI view; all other
    // observers stay private.

    let interaction = MascotInteractionObserver()

    private let idle = IdleActivityObserver()
    private let system = SystemObserver()
    private let session = SessionObserver()
    private let network = NetworkObserver()
    private let time = TimeObserver()
    private let returnGreeting = ReturnGreetingObserver()

    private var observers: [any EnvironmentObserver] {
        [idle, system, session, network, time, returnGreeting, interaction]
    }

    private var started = false

    func start() {
        guard !started else { return }
        started = true
        print("[EnvMon] starting all observers…")

        // The EventBus timeline already records every raw input, so inputs
        // go straight to the callback without a log line each (system::cpuLoad
        // alone arrives every 5 s).
        for observer in observers {
            observer.onInputChanged = { [weak self] name, value in
                self?.onInputChanged?(name, value)
            }
            observer.start()
        }

        print("[EnvMon] all \(observers.count) observers started")
    }

    func stop() {
        guard started else { return }
        started = false
        for observer in observers { observer.stop() }
        print("[EnvMon] all observers stopped")
    }
}
