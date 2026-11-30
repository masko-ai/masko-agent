import Foundation

extension SessionStore: ControlSessionReading {}

extension NotificationStore {
    var interactionRevision: Int {
        reloadGeneration &+ toastGeneration
    }

    var activeRequestNotificationIds: [UUID] {
        pending.map(\.id)
    }

    var firstVisibleActiveRequestId: UUID? {
        pending.first { !collapsed.contains($0.id) }?.id
    }

    var firstActiveRequestId: UUID? {
        pending.first?.id
    }

    var orderedToastEntries: [ControlToastEntry] {
        orderedToasts.map {
            ControlToastEntry(
                notification: $0.notification,
                startedAt: $0.startedAt,
                expiresAt: $0.expiresAt,
                sessionId: $0.sessionId,
                lifecycleIdentity: $0.lifecycleIdentity
            )
        }
    }
}
