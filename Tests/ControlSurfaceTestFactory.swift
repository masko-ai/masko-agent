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

/// A session list tests fill by hand.
@MainActor
final class FakeSessionReader: ControlSessionReading {
    var sessions: [AgentSession] = []

    var activeSessions: [AgentSession] {
        sessions.filter { $0.status == .active }
    }
}

/// A downloader for tests that must never reach the network.
struct OfflineVideoDownloader: VideoDownloading {
    func download(
        from url: URL,
        to stagingURL: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> VideoDownloadResponse {
        throw URLError(.notConnectedToInternet)
    }
}
