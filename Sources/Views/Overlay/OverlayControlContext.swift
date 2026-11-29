import Foundation

/// The control dependencies the overlay panels need, installed once by the
/// app shell.
@MainActor
struct OverlayControlContext {
    let controlSessionSurface: ControlSessionSurface
    let controlInteractionSurface: ControlInteractionSurface
    let mascotSpeechSurface: MascotSpeechSurface
    let agentStatsChannel: AgentStatsDisplayChannel
    let controlFocusSurface: ControlFocusSurface
    let hotkeyManager: GlobalHotkeyManager
    let sessionSwitcherStore: SessionSwitcherStore
    let appMenuStore: AppMenuStore
    /// Retained mascot-anchored presentations consumed by the shared host after
    /// surface arbitration.
    let overlayStore: MascotOverlayStore
    let surfaceDecisionStore: MaskoSurfaceDecisionStore
    let surfaceRehostingStore: MaskoSurfaceRehostingStore
    let mascotInputBus: any MascotInputBus
    let interactionObserver: MascotInteractionObserver?

    /// Logical surfaces mounted in the shared HUD panel. Sharing a physical
    /// renderer does not merge their identity, arbitration, or command policy.
    var surfaceParticipations: [MaskoSurfaceParticipation] {
        [
            sessionSwitcherStore.surfaceParticipation,
            mascotSpeechSurface.surfaceParticipation
        ].compactMap { $0 } + controlInteractionSurface.surfaceParticipations
    }

    init(
        controlSessionSurface: ControlSessionSurface,
        controlInteractionSurface: ControlInteractionSurface,
        mascotSpeechSurface: MascotSpeechSurface = MascotSpeechSurface(),
        agentStatsChannel: AgentStatsDisplayChannel,
        controlFocusSurface: ControlFocusSurface,
        hotkeyManager: GlobalHotkeyManager,
        sessionSwitcherStore: SessionSwitcherStore,
        appMenuStore: AppMenuStore = AppMenuStore(),
        overlayStore: MascotOverlayStore = MascotOverlayStore(),
        surfaceDecisionStore: MaskoSurfaceDecisionStore = MaskoSurfaceDecisionStore(),
        surfaceRehostingStore: MaskoSurfaceRehostingStore = MaskoSurfaceRehostingStore(),
        mascotInputBus: any MascotInputBus,
        interactionObserver: MascotInteractionObserver?
    ) {
        self.controlSessionSurface = controlSessionSurface
        self.controlInteractionSurface = controlInteractionSurface
        self.mascotSpeechSurface = mascotSpeechSurface
        self.agentStatsChannel = agentStatsChannel
        self.controlFocusSurface = controlFocusSurface
        self.hotkeyManager = hotkeyManager
        self.sessionSwitcherStore = sessionSwitcherStore
        self.appMenuStore = appMenuStore
        self.overlayStore = overlayStore
        self.surfaceDecisionStore = surfaceDecisionStore
        self.surfaceRehostingStore = surfaceRehostingStore
        self.mascotInputBus = mascotInputBus
        self.interactionObserver = interactionObserver
    }
}
