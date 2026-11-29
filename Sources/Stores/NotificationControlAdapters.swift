import Foundation

extension SessionStore: ControlSessionReading {}

extension NotificationStore: ControlInteractionReading, ControlInteractionExecutionReading {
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

    var activeInteractionDisplays: [ActiveInteractionDisplay] {
        activeRequestDisplays
    }

    var orderedAskDisplays: [AskInteractionDisplay] {
        activeAskDisplays
    }

    var orderedAskIds: [UUID] {
        activeAskIds
    }

    var firstAskId: UUID? {
        firstActiveAskId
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

    var collapsedIDs: Set<UUID> {
        collapsed
    }

    func askExecution(for id: UUID) -> AskInteractionExecution? {
        activeAskExecution(for: id)
    }

    func activeInteractionDisplay(for id: UUID) -> ActiveInteractionDisplay? {
        activeRequestDisplay(for: id)
    }

    func askDisplay(for id: UUID) -> AskInteractionDisplay? {
        activeAskDisplay(for: id)
    }
}
