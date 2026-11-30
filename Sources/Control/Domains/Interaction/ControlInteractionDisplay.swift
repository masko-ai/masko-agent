import Foundation

struct ActiveInteractionDisplay: Identifiable {
    let id: UUID
    let notification: NotificationMessage
    let state: InteractionDisplayState
    let content: InteractionDisplayContent
    let sessionId: String?
}

extension ActiveInteraction {
    func display(notification: NotificationMessage) -> ActiveInteractionDisplay {
        ActiveInteractionDisplay(
            id: id,
            notification: notification,
            state: displayState,
            content: displayContent,
            sessionId: request.sessionId
        )
    }
}

struct ControlToastEntry {
    let notification: NotificationMessage
    let startedAt: Date
    let expiresAt: Date
    let sessionId: String?
    let lifecycleIdentity: MaskoSurfaceLifecycleIdentity?

    init(
        notification: NotificationMessage,
        startedAt: Date,
        expiresAt: Date,
        sessionId: String?,
        lifecycleIdentity: MaskoSurfaceLifecycleIdentity? = nil
    ) {
        self.notification = notification
        self.startedAt = startedAt
        self.expiresAt = expiresAt
        self.sessionId = sessionId
        self.lifecycleIdentity = lifecycleIdentity
    }
}
