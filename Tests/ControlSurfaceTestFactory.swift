import Foundation
@testable import masko

@MainActor
enum ControlSurfaceTestFactory {
    static func notificationChannel(for store: NotificationStore) -> NotificationChannel {
        NotificationControlComposition(
            notificationStore: store,
            sessionStore: SessionStore()
        ).notificationChannel
    }

    static func ingestNotification(
        title: String = "Notification",
        body: String? = nil,
        category: NotificationCategory = .pluginNotification,
        payloadType: String = PayloadType.toast,
        payload: Data? = nil,
        into store: NotificationStore
    ) -> UUID? {
        let control = NotificationControlComposition(
            notificationStore: store,
            sessionStore: SessionStore()
        )
        let message = NotificationMessage(
            id: UUID(),
            kind: .toast,
            category: category,
            priority: .normal,
            source: .unknown,
            sourceId: "test",
            title: title,
            body: body,
            createdAt: Date(),
            isRead: false,
            readAt: nil,
            resolution: .allowed,
            resolvedAt: Date(),
            snoozedUntil: nil,
            archivedAt: nil,
            isActive: false,
            payloadType: payloadType,
            payload: payload
        )
        return control.notificationChannel.ingest(
            PassiveNotificationRequest(
                message: message,
                shouldSweepOrphanedPending: false
            )
        )
    }

    static func interactionSurface(for store: NotificationStore) -> ControlInteractionSurface {
        NotificationControlComposition(
            notificationStore: store,
            sessionStore: SessionStore()
        ).interactionSurface
    }

    static func agentStatsChannel(displayState: AgentStatsDisplayState = .empty) -> AgentStatsDisplayChannel {
        let channel = AgentStatsDisplayChannel()
        channel.publish(displayState)
        return channel
    }

    static func eventBus(notifications: NotificationStore, sessions: SessionStore) -> EventBus {
        let control = NotificationControlComposition(
            notificationStore: notifications,
            sessionStore: sessions
        )
        return EventBus(
            notificationCounts: { notifications.counts },
            runtimeControlPorts: control.runtimeControlPorts,
            interactionCoordinator: control.interactionCoordinator
        )
    }
}

/// A mascot input bus that drops everything, for overlay fixtures that do not
/// look at mascot inputs.
@MainActor
final class NoopMascotInputBus: MascotInputBus {
    func publish(_ input: MascotInput) {}

    func subscribe(
        stage: MascotInputStage?,
        name: String?,
        onInput: @escaping (MascotInput) -> Void
    ) -> MascotInputSubscription {
        MascotInputSubscription(stage: stage, name: name)
    }

    func unsubscribe(_ subscription: MascotInputSubscription) {}
}
