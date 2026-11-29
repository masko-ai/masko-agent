import Foundation

struct ActiveInteractionDisplay: Identifiable {
    let id: UUID
    let notification: NotificationMessage
    let state: InteractionDisplayState
    let content: InteractionDisplayContent
    let sessionId: String?
}

struct AskInteractionDisplay: Identifiable {
    let id: UUID
    let notification: NotificationMessage
    let state: InteractionDisplayState
    let content: InteractionDisplayContent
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

extension PluginAskState {
    var display: AskInteractionDisplay {
        AskInteractionDisplay(
            id: id,
            notification: message,
            state: displayState,
            content: displayContent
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

@MainActor
protocol ControlInteractionReading: AnyObject {
    var activeRequestNotificationIds: [UUID] { get }
    var firstVisibleActiveRequestId: UUID? { get }
    var firstActiveRequestId: UUID? { get }
    var activeInteractionDisplays: [ActiveInteractionDisplay] { get }
    var orderedAskIds: [UUID] { get }
    var firstAskId: UUID? { get }
    var orderedAskDisplays: [AskInteractionDisplay] { get }
    var orderedToastEntries: [ControlToastEntry] { get }
    var oldestToastId: UUID? { get }
    var interactionRevision: Int { get }
    var collapsedIDs: Set<UUID> { get }

    func activeInteractionDisplay(for id: UUID) -> ActiveInteractionDisplay?
    func askDisplay(for id: UUID) -> AskInteractionDisplay?
    func interactionState(for id: UUID) -> RequestInteractionState
}

@MainActor
protocol ControlInteractionExecutionReading: AnyObject {
    var firstVisibleActiveRequestId: UUID? { get }
    var firstAskId: UUID? { get }

    func activeInteractionExecution(for id: UUID) -> ActiveInteractionExecution?
    func askExecution(for id: UUID) -> AskInteractionExecution?
}
