import AppKit
import Foundation

@MainActor
struct AppStoreRuntimeCallbacks {
    let mascotRuntimeSurface: () -> (any MascotOverlayRuntimeSurface)?
    let mascotPlacementSurface: () -> (any MascotOverlayPlacementSurface)?
}

@MainActor
struct AppStoreRuntimeComponents {
    let control: NotificationControlComposition
    let bus: EventBus
    let runtimeManager: AppRuntimeManager
    let connectorRegistry: ConnectorRegistry
    let hookRouter: LocalHookRouter
    let sessionReconciler: AgentSessionReconciler
    let maskoCoreApp: MaskoCoreSystemApp
    let claudeCodeSource: ClaudeCodeSource
    let codexSource: CodexSource
    let kimiCodeSource: KimiCodeSource
    let grokBuildSource: GrokBuildSource
    let openCodeSource: OpenCodeSource
    let cursorSource: CursorSource
    let hermesSource: HermesSource
}

@MainActor
enum AppStoreRuntimeBootstrap {
    static func build(
        notificationStore: NotificationStore,
        sessionStore: SessionStore,
        tokenLedger: TokenLedger,
        localServer: LocalServer,
        callbacks: AppStoreRuntimeCallbacks
    ) -> AppStoreRuntimeComponents {

        let control = NotificationControlComposition(
            notificationStore: notificationStore,
            sessionStore: sessionStore
        )
        let bus = EventBus(
            notificationCounts: { notificationStore.counts },
            runtimeControlPorts: control.runtimeControlPorts,
            interactionCoordinator: control.interactionCoordinator
        )

        let claudeCodeSource = ClaudeCodeSource()
        let codexSource = CodexSource(terminalFocusChannel: control.terminalFocusChannel)
        let kimiCodeSource = KimiCodeSource(
            terminalFocusChannel: control.terminalFocusChannel
        )
        let grokBuildSource = GrokBuildSource(
            terminalFocusChannel: control.terminalFocusChannel
        )
        let openCodeSource = OpenCodeSource(localServer: localServer)
        let cursorSource = CursorSource()
        let hermesSource = HermesSource(localServer: localServer)

        let connectorRegistry = ConnectorRegistry()
        connectorRegistry.register(claudeCodeSource)
        connectorRegistry.register(codexSource)
        connectorRegistry.register(kimiCodeSource)
        connectorRegistry.register(grokBuildSource)
        connectorRegistry.register(openCodeSource)
        connectorRegistry.register(cursorSource)
        connectorRegistry.register(hermesSource)

        let maskoCoreApp = MaskoCoreSystemApp()

        let runtimeManager = AppRuntimeManager(
            controlPorts: control.runtimeControlPorts,
            tokenLedger: tokenLedger,
            recordSession: { event in
                sessionStore.recordSessionEvent(event)
                control.syncAgentStats()
            },
            currentSessionActivity: { source in
                sessionStore.activity(for: source)
            },
            observeSessionActivity: { source, observer in
                let id = sessionStore.observePhases {
                    observer(sessionStore.activity(for: source))
                }
                return AgentSessionActivitySubscription(id: id)
            },
            stopObservingSessionActivity: { subscription in
                sessionStore.removePhaseObserver(subscription.id)
            },
            connectorRegistry: connectorRegistry,
            onPlaceMascot: { preference, animated in
                callbacks.mascotPlacementSurface()?.placeMascot(preference, animated: animated)
            },
            onMascotSupportsInput: { name in
                callbacks.mascotRuntimeSurface()?.supportsMascotInput(name) ?? false
            },
            isMascotReactionPending: { requestId in
                callbacks.mascotRuntimeSurface()?.isMascotReactionPending(requestId: requestId) ?? false
            }
        )
        runtimeManager.register(maskoCoreApp)
        for spec in AgentAppSpec.all {
            runtimeManager.register(AgentSystemApp(spec: spec))
        }

        let hookRouter = LocalHookRouter(
            localServer: localServer,
            registry: connectorRegistry
        )
        let sessionReconciler = AgentSessionReconciler(
            sessionStore: sessionStore,
            onChanged: {
                control.syncAgentStats()
            }
        )

        // Token recording from the transcript is a side-effect of the monitors
        // (idempotent via TokenLedger's persisted byte offset). The monitors
        // themselves are owned by ClaudeCodeSource (one per registered Claude
        // account root), mirroring how CodexSessionMonitor is owned by
        // CodexSource - so their synthesized lifecycle events flow through the
        // SAME connector fan-out and reach the Claude Code AgentSystemApp, which
        // owns all Claude activity meaning. The source re-applies this callback to
        // monitors created on account-registry rebuilds.
        claudeCodeSource.onTranscriptReadable = { path, sessionId, cwd in
            tokenLedger.recordTranscript(
                path: path, sessionId: sessionId, cwd: cwd, fallbackModel: nil
            )
        }

        return AppStoreRuntimeComponents(
            control: control,
            bus: bus,
            runtimeManager: runtimeManager,
            connectorRegistry: connectorRegistry,
            hookRouter: hookRouter,
            sessionReconciler: sessionReconciler,
            maskoCoreApp: maskoCoreApp,
            claudeCodeSource: claudeCodeSource,
            codexSource: codexSource,
            kimiCodeSource: kimiCodeSource,
            grokBuildSource: grokBuildSource,
            openCodeSource: openCodeSource,
            cursorSource: cursorSource,
            hermesSource: hermesSource
        )
    }
}
