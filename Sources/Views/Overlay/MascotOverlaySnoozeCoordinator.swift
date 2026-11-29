import Foundation

protocol MascotOverlaySnoozeTimer: AnyObject {
    func invalidate()
}

extension Timer: MascotOverlaySnoozeTimer {}

@MainActor
final class MascotOverlaySnoozeCoordinator {
    typealias WakeScheduler = (TimeInterval, @escaping @MainActor () -> Void) -> (any MascotOverlaySnoozeTimer)?
    typealias StateProvider = () -> Bool
    typealias ConfigProvider = () -> MaskoAnimationConfig?
    typealias ToastEffect = (Int) -> Void
    typealias HideEffect = (Bool) -> Void
    typealias ShowConfigEffect = (MaskoAnimationConfig) -> Void

    private let isActive: StateProvider
    private let isEnabled: StateProvider
    private let currentConfig: ConfigProvider
    private let showToast: ToastEffect
    private let hideOverlay: HideEffect
    private let showConfigOverlay: ShowConfigEffect
    private let preferences: MascotOverlayPreferences
    private let now: () -> Date
    private let scheduleWake: WakeScheduler
    private var snoozeTimer: (any MascotOverlaySnoozeTimer)?
    private var snoozedConfig: MaskoAnimationConfig?

    private(set) var isSnoozed = false
    private(set) var snoozeEndDate: Date?

    init(
        isActive: @escaping StateProvider,
        isEnabled: @escaping StateProvider,
        currentConfig: @escaping ConfigProvider,
        showToast: @escaping ToastEffect,
        hideOverlay: @escaping HideEffect,
        showConfigOverlay: @escaping ShowConfigEffect,
        preferences: MascotOverlayPreferences = MascotOverlayPreferences(),
        now: @escaping () -> Date = Date.init,
        scheduleWake: WakeScheduler? = nil
    ) {
        self.isActive = isActive
        self.isEnabled = isEnabled
        self.currentConfig = currentConfig
        self.showToast = showToast
        self.hideOverlay = hideOverlay
        self.showConfigOverlay = showConfigOverlay
        self.preferences = preferences
        self.now = now
        self.scheduleWake = scheduleWake ?? Self.defaultWakeScheduler
    }

    func snooze(minutes: Int) {
        guard isActive(), let config = currentConfig() else { return }

        snoozedConfig = config

        let endDate: Date
        if minutes > 0 {
            endDate = now().addingTimeInterval(TimeInterval(minutes * 60))
        } else {
            endDate = .distantFuture
        }
        snoozeEndDate = endDate
        isSnoozed = true
        preferences.snoozeEndDate = endDate

        showToast(minutes)
        hideOverlay(false)

        if minutes > 0 {
            scheduleWakeTimer(after: TimeInterval(minutes * 60))
        }
    }

    func restoreIfNeeded(config: MaskoAnimationConfig?) -> Bool {
        guard let endDate = preferences.snoozeEndDate else { return false }
        guard endDate > now() else {
            preferences.snoozeEndDate = nil
            return false
        }

        guard let config else {
            preferences.snoozeEndDate = nil
            return false
        }

        restoreSnoozedState(config: config, endDate: endDate)
        if endDate != .distantFuture {
            scheduleWakeTimer(after: endDate.timeIntervalSince(now()))
        }
        return true
    }

    private func restoreSnoozedState(config: MaskoAnimationConfig, endDate: Date) {
        snoozedConfig = config
        snoozeEndDate = endDate
        isSnoozed = true
    }

    func scheduleWakeTimer(after interval: TimeInterval) {
        snoozeTimer?.invalidate()
        snoozeTimer = scheduleWake(interval) { [weak self] in
            self?.wakeFromSnooze()
        }
    }

    func wakeFromSnooze() {
        snoozeTimer?.invalidate()
        snoozeTimer = nil
        let config = snoozedConfig
        snoozedConfig = nil
        snoozeEndDate = nil
        isSnoozed = false
        preferences.snoozeEndDate = nil

        if isEnabled(), let config {
            showConfigOverlay(config)
        }
    }

    func cancelSnooze() {
        snoozeTimer?.invalidate()
        snoozeTimer = nil
        snoozedConfig = nil
        snoozeEndDate = nil
        isSnoozed = false
        preferences.snoozeEndDate = nil
    }

    private static func defaultWakeScheduler(
        interval: TimeInterval,
        wake: @escaping @MainActor () -> Void
    ) -> (any MascotOverlaySnoozeTimer)? {
        Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { _ in
            Task { @MainActor in wake() }
        }
    }
}
