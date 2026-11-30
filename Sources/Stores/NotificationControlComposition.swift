import Foundation

@MainActor
struct NotificationControlComposition {
    let notificationChannel: NotificationChannel
    let interactionActionRouter: InteractionActionRouter
    let interactionReader: NotificationStore
    let interactionSurface: ControlInteractionSurface
    let mascotSpeechSurface: MascotSpeechSurface
    let agentStatsChannel: AgentStatsDisplayChannel
    let runtimeControlPorts: AppRuntimeControlPorts
    let interactionCoordinator: ControlInteractionCoordinator
    let sessionSurface: ControlSessionSurface
    let terminalFocusChannel: TerminalFocusChannel

    private let agentStatsSourceFilter = AgentStatsSourceFilter()

    func focusSurface(
        sessionListOpenHandler: @escaping ControlFocusSurface.SessionListOpenHandler
    ) -> ControlFocusSurface {
        ControlFocusSurface(
            interactionSurface: interactionSurface,
            sessionReader: sessionReader,
            interactionActionRouter: interactionActionRouter,
            terminalFocusChannel: terminalFocusChannel,
            sessionListOpenHandler: sessionListOpenHandler
        )
    }

    private let sessionReader: any ControlSessionReading

    init(notificationStore: NotificationStore, sessionStore: SessionStore) {
        let ports = notificationStore.controlPorts
        let notificationChannel = ports.notificationChannel
        let terminalFocusChannel = TerminalFocusChannel(sessionReader: sessionStore)
        let interactionActionRouter = InteractionActionRouter(
            resolver: ports.responseResolver,
            interactionReader: notificationStore,
            sessionReader: sessionStore,
            terminalFocusChannel: terminalFocusChannel
        )
        let mascotSpeechSurface = MascotSpeechSurface()
        let hapticFeedbackChannel = HapticFeedbackChannel()
        let interactionSurface = ControlInteractionSurface(
            readModel: notificationStore,
            actionRouter: interactionActionRouter,
            lifecycleEvents: ports.lifecycleEvents,
            notificationChannel: notificationChannel
        )
        let agentStatsDisplayChannel = AgentStatsDisplayChannel()
        self.notificationChannel = notificationChannel
        self.interactionActionRouter = interactionActionRouter
        self.interactionReader = notificationStore
        self.interactionSurface = interactionSurface
        self.mascotSpeechSurface = mascotSpeechSurface
        self.agentStatsChannel = agentStatsDisplayChannel
        self.runtimeControlPorts = AppRuntimeControlPorts(
            notificationChannel: notificationChannel,
            interactionLifecycle: ports.interactionLifecycle,
            mascotSpeechSurface: mascotSpeechSurface,
            hapticFeedbackChannel: hapticFeedbackChannel
        )
        self.interactionCoordinator = ControlInteractionCoordinator(
            interactionAdder: ports.interactionChannel,
            nativePromptPreviewReleaser: ports.responseResolver,
            lifecycleEvents: ports.lifecycleEvents
        )
        let sessionSurface = ControlSessionSurface(sessionReader: sessionStore)
        self.sessionSurface = sessionSurface
        self.terminalFocusChannel = terminalFocusChannel
        self.sessionReader = sessionStore
        // A session the reconciler ends sends no SessionEnd hook, so its
        // cards close here (invariant I08).
        let interactionLifecycle = ports.interactionLifecycle
        sessionStore.observeEndedSessions { sessionIds in
            interactionLifecycle.dismissForSessions(sessionIds)
        }
        interactionSurface.onActiveRequestCountChanged { [agentStatsSourceFilter] in
            Self.syncAgentStats(
                sessionSurface: sessionSurface,
                interactionSurface: interactionSurface,
                channel: agentStatsDisplayChannel,
                allowedSourceAppIds: agentStatsSourceFilter.allowedSourceAppIds
            )
        }
        syncAgentStats()
    }

    func syncAgentStats() {
        Self.syncAgentStats(
            sessionSurface: sessionSurface,
            interactionSurface: interactionSurface,
            channel: agentStatsChannel,
            allowedSourceAppIds: agentStatsSourceFilter.allowedSourceAppIds
        )
    }

    func setActiveAgentStatsSourceAppIds(_ appIds: Set<String>?) {
        agentStatsSourceFilter.allowedSourceAppIds = appIds
        syncAgentStats()
    }

    private static func syncAgentStats(
        sessionSurface: ControlSessionSurface,
        interactionSurface: ControlInteractionSurface,
        channel: AgentStatsDisplayChannel,
        allowedSourceAppIds: Set<String>?
    ) {
        channel.publish(sessionSurface.agentStatsDisplayState(
            allowedSourceAppIds: allowedSourceAppIds,
            activeInteractionCount: interactionSurface.activeRequestNotificationCount(
                allowedSourceAppIds: allowedSourceAppIds
            ),
            activeRequestSourceIds: interactionSurface.activeRequestSourceIds(
                allowedSourceAppIds: allowedSourceAppIds
            )
        ))
    }
}

@MainActor
private final class AgentStatsSourceFilter {
    var allowedSourceAppIds: Set<String>?
}
