import Foundation

struct ToastNotificationDelivery {
    let message: NotificationMessage
    let sessionId: String?
    let duration: TimeInterval
    let dedupeKey: String?
    let lifecycleIdentity: MaskoSurfaceLifecycleIdentity?
}

struct PassiveNotificationRequest {
    let message: NotificationMessage
    let shouldSweepOrphanedPending: Bool
}

@MainActor
protocol NotificationChannelBackend: AnyObject {
    func persistPassiveNotification(_ request: PassiveNotificationRequest)
    func persistToastNotification(_ delivery: ToastNotificationDelivery)
    func dismissToastNotification(id: UUID)
    func dismissToastNotificationsForSession(_ sessionId: String)
}

@MainActor
final class NotificationChannel {
    private weak var backend: (any NotificationChannelBackend)?

    init(backend: any NotificationChannelBackend) {
        self.backend = backend
    }

    @discardableResult
    func ingest(_ request: PassiveNotificationRequest) -> UUID? {
        backend?.persistPassiveNotification(request)
        return request.message.id
    }

    @discardableResult
    func showToast(
        title: String,
        body: String? = nil,
        category: NotificationCategory = .pluginNotification,
        sourceId: String? = nil,
        payloadType: String? = nil,
        payload: Data? = nil,
        sessionId: String? = nil,
        duration: TimeInterval,
        dedupeKey: String? = nil,
        lifecycleIdentity: MaskoSurfaceLifecycleIdentity? = nil
    ) -> UUID {
        let resolvedType: String
        let resolvedPayload: Data?
        if let payloadType, let payload {
            resolvedType = payloadType
            resolvedPayload = payload
        } else {
            resolvedType = PayloadType.toast
            resolvedPayload = try? JSONEncoder().encode(
                ToastPayload(
                    pluginId: sourceId ?? "internal",
                    title: title,
                    body: body
                )
            )
        }
        let source = ControlSource(sourceId, fallback: "internal")

        let toastId = UUID()
        let message = NotificationMessage(
            id: toastId,
            kind: .toast,
            category: category,
            priority: .normal,
            source: source.legacyAgentSource,
            sourceId: source.rawId,
            title: title,
            body: body,
            createdAt: Date(),
            isRead: true,
            readAt: Date(),
            resolution: .allowed,
            resolvedAt: Date(),
            snoozedUntil: nil,
            archivedAt: nil,
            isActive: false,
            payloadType: resolvedType,
            payload: resolvedPayload
        )

        backend?.persistToastNotification(
            ToastNotificationDelivery(
                message: message,
                sessionId: sessionId,
                duration: duration,
                dedupeKey: dedupeKey,
                lifecycleIdentity: lifecycleIdentity
            )
        )
        return toastId
    }

    func dismissToast(id: UUID) {
        backend?.dismissToastNotification(id: id)
    }

    func dismissToastsForSession(_ sessionId: String) {
        backend?.dismissToastNotificationsForSession(sessionId)
    }
}
