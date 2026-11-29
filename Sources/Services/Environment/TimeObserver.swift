import Foundation

/// Time-of-day, weekday, uptime.
///
/// Paired state:
///   - `time::isWeekend` / `time::weekendStarted` / `time::weekendEnded`
///
/// Pure numbers (no pair needed; canvas uses comparison operators):
///   - `time::partOfDay` (0..3)
///   - `time::hour` (0..23)
///   - `time::mascotUptime` (seconds)
///
/// Pure triggers (2 s auto-reset):
///   - `time::calendarDayRollover`
///   - `time::timezoneChanged`
@MainActor
final class TimeObserver: EnvironmentObserver {
    var onInputChanged: ((String, ConditionValue) -> Void)?

    private var bucketTimer: Timer?
    private var uptimeTimer: Timer?
    private var midnightTimer: Timer?
    private var tzObserver: NSObjectProtocol?

    private var startDate: Date?
    private var lastBucket: Int?
    private var lastHour: Int?
    private var lastWeekend: Bool?

    func start() {
        startDate = Date()
        emitBuckets()

        bucketTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.emitBuckets() }
        }

        uptimeTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.emitUptime() }
        }
        emitUptime()

        scheduleMidnight()

        tzObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.emitPulse("time::timezoneChanged")
                self?.scheduleMidnight()
            }
        }
        emit("time::timezoneChanged", .bool(false))
        emit("time::calendarDayRollover", .bool(false))
    }

    func stop() {
        bucketTimer?.invalidate(); bucketTimer = nil
        uptimeTimer?.invalidate(); uptimeTimer = nil
        midnightTimer?.invalidate(); midnightTimer = nil
        if let o = tzObserver { NotificationCenter.default.removeObserver(o) }
        tzObserver = nil
    }

    private func emitBuckets() {
        let cal = Calendar.current
        let now = Date()
        let hour = cal.component(.hour, from: now)
        let weekday = cal.component(.weekday, from: now)

        let bucket: Int = {
            switch hour {
            case 6...11:  return 1
            case 12...17: return 2
            case 18...21: return 3
            default:      return 0
            }
        }()

        if bucket != lastBucket {
            lastBucket = bucket
            emit("time::partOfDay", .number(Double(bucket)))
        }
        if hour != lastHour {
            lastHour = hour
            emit("time::hour", .number(Double(hour)))
        }
        emitPaired(
            state: "time::isWeekend",
            entered: "time::weekendStarted",
            exited: "time::weekendEnded",
            value: (weekday == 1 || weekday == 7),
            last: &lastWeekend
        )
    }

    private func emitUptime() {
        guard let start = startDate else { return }
        let seconds = Date().timeIntervalSince(start)
        emit("time::mascotUptime", .number(seconds))
    }

    private func scheduleMidnight() {
        midnightTimer?.invalidate()
        let cal = Calendar.current
        let now = Date()
        guard let nextMidnight = cal.nextDate(
            after: now, matching: DateComponents(hour: 0, minute: 0, second: 1),
            matchingPolicy: .nextTime
        ) else { return }
        let interval = nextMidnight.timeIntervalSince(now)
        midnightTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.emitPulse("time::calendarDayRollover")
                self?.emitBuckets()
                self?.scheduleMidnight()
            }
        }
    }
}
