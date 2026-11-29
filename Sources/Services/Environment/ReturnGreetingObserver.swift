import Foundation

/// Emits `activity::returnedAfterAbsence` once at launch when the user has
/// been away for more than 1 hour since the last time Masko ran. This is
/// the single highest-ROI signal per the research: reunion animations
/// create the strongest emotional attachment.
///
/// Emitted inputs:
///   - `activity::returnedAfterAbsence` (bool, true for 5s after launch
///     if absence exceeded threshold)
///   - `activity::awayDuration` (number seconds since last-seen)
///
/// Uses UserDefaults for persistence. Updates `lastSeenAt` every 5 min
/// while running so an app crash doesn't claim hours of absence.
@MainActor
final class ReturnGreetingObserver: EnvironmentObserver {
    var onInputChanged: ((String, ConditionValue) -> Void)?

    private let lastSeenKey = "env::lastSeenAt"
    private let threshold: TimeInterval = 60 * 60   // 1 hour
    private var heartbeat: Timer?

    func start() {
        let defaults = UserDefaults.app
        let last = defaults.object(forKey: lastSeenKey) as? Date ?? .distantPast
        let away = Date().timeIntervalSince(last)

        emit("activity::awayDuration", .number(max(0, away)))
        // The "returned" flag stays up for 5 s so the reunion edge fires once.
        if away > threshold {
            emitPulse("activity::returnedAfterAbsence", seconds: 5)
        } else {
            emit("activity::returnedAfterAbsence", .bool(false))
        }

        // Heartbeat: update lastSeen every 5 min while alive.
        defaults.set(Date(), forKey: lastSeenKey)
        let key = lastSeenKey
        heartbeat = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            UserDefaults.app.set(Date(), forKey: key)
        }
    }

    func stop() {
        heartbeat?.invalidate()
        heartbeat = nil
        UserDefaults.app.set(Date(), forKey: lastSeenKey)
    }
}
