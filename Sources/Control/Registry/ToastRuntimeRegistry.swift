import Foundation

struct ToastState {
    let notification: NotificationMessage
    let startedAt: Date
    let expiresAt: Date
    /// Stops the toast's expiry.
    let cancelExpiry: () -> Void
    let sessionId: String?
    let dedupeKey: String?
    let lifecycleIdentity: MaskoSurfaceLifecycleIdentity?
}

@MainActor
final class ToastRuntimeRegistry {
    /// Starts the expiry of one toast after a delay and returns how to stop
    /// it. Injected so tests run expiry on their own clock.
    typealias ExpiryScheduler = @MainActor (
        _ delay: TimeInterval,
        _ fire: @escaping @MainActor () -> Void
    ) -> () -> Void

    private(set) var toasts: [UUID: ToastState] = [:]
    private let now: () -> Date
    private let scheduleExpiry: ExpiryScheduler

    init(
        now: @escaping () -> Date = Date.init,
        scheduleExpiry: @escaping ExpiryScheduler = ToastRuntimeRegistry.timerExpiry
    ) {
        self.now = now
        self.scheduleExpiry = scheduleExpiry
    }

    /// One run-loop timer per toast.
    static func timerExpiry(
        _ delay: TimeInterval,
        _ fire: @escaping @MainActor () -> Void
    ) -> () -> Void {
        let timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
            Task { @MainActor in fire() }
        }
        return { timer.invalidate() }
    }

    var orderedToasts: [ToastState] {
        toasts.values.sorted { $0.startedAt < $1.startedAt }
    }

    var oldestToastId: UUID? {
        orderedToasts.first?.notification.id
    }

    func show(
        _ delivery: ToastNotificationDelivery,
        onExpire: @escaping (UUID) -> Void
    ) {
        let message = delivery.message
        replaceActiveToast(matching: delivery)
        let now = now()
        let cancelExpiry = scheduleExpiry(max(delivery.duration, 0.1)) {
            onExpire(message.id)
        }
        toasts[message.id] = ToastState(
            notification: message,
            startedAt: now,
            expiresAt: now.addingTimeInterval(delivery.duration),
            cancelExpiry: cancelExpiry,
            sessionId: delivery.sessionId,
            dedupeKey: delivery.dedupeKey,
            lifecycleIdentity: delivery.lifecycleIdentity
        )
    }

    private func replaceActiveToast(matching delivery: ToastNotificationDelivery) {
        guard let dedupeKey = delivery.dedupeKey else { return }
        let sourceId = delivery.message.sourceId
        let ids = toasts.compactMap { id, state in
            state.notification.sourceId == sourceId
                && state.dedupeKey == dedupeKey
                ? id
                : nil
        }
        for id in ids {
            _ = dismiss(id: id)
        }
    }

    @discardableResult
    func dismiss(id: UUID) -> Bool {
        guard let state = toasts.removeValue(forKey: id) else { return false }
        state.cancelExpiry()
        return true
    }

    @discardableResult
    func dismissForSession(_ sessionId: String) -> Bool {
        let ids = toasts.compactMap { id, state in
            state.sessionId == sessionId ? id : nil
        }
        for id in ids {
            _ = dismiss(id: id)
        }
        return !ids.isEmpty
    }

    func clear() {
        for state in toasts.values {
            state.cancelExpiry()
        }
        toasts.removeAll()
    }
}
