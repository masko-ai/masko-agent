import Foundation

struct ToastState {
    let notification: NotificationMessage
    let startedAt: Date
    let expiresAt: Date
    let timer: Timer
    let sessionId: String?
    let dedupeKey: String?
    let lifecycleIdentity: MaskoSurfaceLifecycleIdentity?
}

@MainActor
final class ToastRuntimeRegistry {
    private(set) var toasts: [UUID: ToastState] = [:]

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
        let now = Date()
        let timer = Timer.scheduledTimer(withTimeInterval: max(delivery.duration, 0.1), repeats: false) { _ in
            Task { @MainActor in onExpire(message.id) }
        }
        toasts[message.id] = ToastState(
            notification: message,
            startedAt: now,
            expiresAt: now.addingTimeInterval(delivery.duration),
            timer: timer,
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
        state.timer.invalidate()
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
            state.timer.invalidate()
        }
        toasts.removeAll()
    }
}
