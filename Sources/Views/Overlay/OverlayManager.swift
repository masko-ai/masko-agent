import AppKit
import SwiftUI

/// NSHostingController subclass that supports transparent background
final class TransparentHostingController<Content: View>: NSHostingController<Content> {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.isOpaque = false
        view.layer?.masksToBounds = false
    }
}

/// Manages the floating mascot overlay panel lifecycle.
/// Uses two panels: a fixed-size mascot panel and a child HUD panel above it.
@MainActor
@Observable
final class OverlayManager {
    private(set) var isOverlayActive = false
    private(set) var currentConfig: MaskoAnimationConfig?
    /// Sets a canvas input for the agent-driven moves (walk, point, play).
    var onDirectorInput: ((String, Bool, Double?) -> Void)?
    private var directorStorage: MascotDirector?
    private var visitorStorage: MascotVisitorPresenter?

    /// Shows other mascots visiting with a message.
    var visitor: MascotVisitorPresenter {
        if let visitorStorage { return visitorStorage }
        let made = MascotVisitorPresenter(resident: { [weak self] in
            self?.panel?.isVisible == true ? self?.panel?.frame : nil
        })
        visitorStorage = made
        return made
    }
    /// The player runtime playing the desk mascot.
    private(set) var currentRuntime: MascotPlayerRuntime?
    var onMascotPlacementChangedForMaskoApps: (() -> Void)?
    /// The player finished the reactions these one-off requests asked for.
    var onMascotReactionsFinished: ((Set<String>) -> Void)?
    /// A link refresh found a new release of the mascot on the desk.
    var onMascotReleaseAvailable: (() -> Void)?
    /// Hides the Size level's drag handle after this long without a drag.
    static let resizeHandleIdleSeconds: Double = 8
    private var resizeHandleHideTask: Task<Void, Never>?
    private var mascotFrameObservers: [NSObjectProtocol] = []
    /// The mascot panel's player stage, while the panel shows one.
    @ObservationIgnored private var installedPlayerOverlayModel: MascotPlayerOverlayModel?
    var onPersistentMascotRuntimeCommitted: ((MaskoAnimationConfig) -> Void)?
    var persistentMascotAnalyticsIdentity: ((MaskoAnimationConfig) -> MascotAnalyticsIdentity?)?

    private var mascotPanelSet: MascotOverlayPanelSet?
    private var panel: OverlayPanel? { mascotPanelSet?.mascotPanel }           // Mascot video, fixed size
    private var permissionPanel: OverlayPanel? { mascotPanelSet?.permissionPanel } // Permission prompts, smart-positioned
    private let observerBag = OverlayObserverBag()

    var currentMascotFrameForApps: NSRect? {
        panel?.mascotPlacementScreenFrame
    }

    /// Host-rendered space participation uses the physical shared-host
    /// frame. The mascot frame is only a startup fallback before that child
    /// panel exists.
    private var activeMascotOverlayHostFrame: NSRect? {
        Self.mascotOverlayHostFrame(
            overlayHostFrame: visibleFrame(of: mascotPanelSet?.overlayHostPanel),
            mascotFrame: currentMascotFrameForApps
        )
    }

    static func mascotOverlayHostFrame(
        overlayHostFrame: NSRect?,
        mascotFrame: NSRect?
    ) -> NSRect? {
        overlayHostFrame ?? mascotFrame
    }

    var currentSurfaceParticipants: [MaskoSurfaceParticipant] {
        var participantsByID: [String: MaskoSurfaceParticipant] = [:]
        func mount(_ participation: MaskoSurfaceParticipation?, in frame: NSRect?) {
            guard let participation, let frame else { return }
            participantsByID[participation.id] = participation.participant(frame: frame)
        }
        mount(displayState.statsSurfaceParticipation, in: activeNativeStatsFrame)
        mount(
            snoozeToastPresenter.surfaceParticipation,
            in: snoozeToastPresenter.surfaceFrame
        )
        if let frame = visibleFrame(of: permissionPanel) {
            for participation in installedControlContext?.surfaceParticipations ?? [] {
                mount(participation, in: frame)
            }
        }
        if let frame = activeMascotOverlayHostFrame {
            for participation in installedControlContext?.overlayStore.hostSurfaceParticipations ?? [] {
                mount(participation, in: frame)
            }
        }
        // Expanded UI rehosts the same logical interaction surface in another
        // panel. Mounting it last changes geometry without creating a second
        // participant, shortcut route, or arbitration identity.
        mount(
            presentationCoordinator?.rehostedSurfaceParticipation,
            in: activeExpandedPanel?.frame
        )
        return participantsByID.values.sorted { $0.id < $1.id }
    }

    private func visibleFrame(of panel: NSPanel?) -> NSRect? {
        guard let panel, panel.isVisible else { return nil }
        return panel.frame
    }

    // Overlay enabled/disabled (notification-only mode)
    // Stored property so @Observable can track it for SwiftUI reactivity
    private(set) var isOverlayEnabled: Bool = preferences.isOverlayEnabled

    var hasEverActivatedMascot: Bool {
        Self.preferences.hasActivatedMascot
    }

    static func startupMascotConfig(from mascots: [SavedMascot]) -> MaskoAnimationConfig? {
        if let ko = mascots.first(where: {
            $0.isAllowedLibraryMascot &&
                KoMascotIdentity.matches(
                    listingId: $0.listingId,
                    slug: $0.templateSlug,
                    visibleName: $0.config.name,
                    publicCanvasId: $0.publicCanvasId
                )
        }) {
            return ko.config
        }
        if let first = mascots.first(where: { $0.isAllowedLibraryMascot }) {
            return first.config
        }
        return nil
    }

    var isSnoozed: Bool {
        snoozeCoordinator?.isSnoozed ?? false
    }

    var snoozeEndDate: Date? {
        snoozeCoordinator?.snoozeEndDate
    }

    private static let preferences = MascotOverlayPreferences()
    private let resizeState = MascotOverlayResizeState(preferences: OverlayManager.preferences)
    private let displayState = MascotOverlayDisplayState(preferences: OverlayManager.preferences)
    var onSurfaceParticipationChanged: (() -> Void)? {
        get { displayState.onSurfaceParticipationChanged }
        set {
            displayState.onSurfaceParticipationChanged = newValue
            snoozeToastPresenter.onSurfaceParticipationChanged = newValue
        }
    }

    // The idle stats pill always auto-hides (not user-toggleable). The delay
    // comes from the saved overlay preference, 15 s by default.
    let autoHideDelay: TimeInterval = preferences.autoHideDelay

    // Control dependencies are installed once by the app shell before overlay
    // surfaces are exposed back to AppStore.
    @ObservationIgnored private(set) var installedControlContext: OverlayControlContext?
    private var presentationCoordinator: OverlayPresentationCoordinator?
    private var movementCoordinator: MascotOverlayMovementCoordinator?
    private var modeLifecycleCoordinator: MascotOverlayModeLifecycleCoordinator?
    private var snoozeCoordinator: MascotOverlaySnoozeCoordinator?
    private let snoozeToastPresenter = MascotOverlaySnoozeToastPresenter()
    private var permissionInputCoordinator: MascotPermissionInputCoordinator?
    private var permissionPanelLifecycleCoordinator: MascotPermissionPanelLifecycleCoordinator?
    private var statsAutoHide: MascotStatsAutoHide?
    private var hudLayout: MascotHUDLayout?
    private var observerCoordinator: MascotOverlayObserverCoordinator?
    private var panelInteractionCoordinator: MascotOverlayPanelInteractionCoordinator?
    @ObservationIgnored private var activationEffectsCoordinator: MascotOverlayActivationEffectsCoordinator?
    private var panelInstallCoordinator: MascotOverlayPanelInstallCoordinator?
    private var runtimeControlCoordinator: MascotOverlayRuntimeControlCoordinator?
    private var launchCommitter: MascotLaunchCommitter?
    private var cachedMascotLauncher: MascotLauncher?
    private var panelBuilder: MascotPanelBuilder?
    private var panelRoutingCoordinator: MascotOverlayPanelRoutingCoordinator?

    func installControlContext(_ context: OverlayControlContext) {
        installedControlContext = context
        displayState.onStatsGeometryChanged = { [weak self] in
            guard let self else { return }
            self.scheduleHUDReposition()
            self.onSurfaceParticipationChanged?()
        }
    }

    private var requiredControlContext: OverlayControlContext {
        guard let installedControlContext else {
            preconditionFailure("Overlay control context must be installed before overlay runtime use")
        }
        return installedControlContext
    }

    private var controlSessionSurface: ControlSessionSurface {
        requiredControlContext.controlSessionSurface
    }

    private var controlInteractionSurface: ControlInteractionSurface {
        requiredControlContext.controlInteractionSurface
    }

    private var controlFocusSurface: ControlFocusSurface {
        requiredControlContext.controlFocusSurface
    }

    private var hotkeyManager: GlobalHotkeyManager {
        requiredControlContext.hotkeyManager
    }

    private var sessionSwitcherStore: SessionSwitcherStore {
        requiredControlContext.sessionSwitcherStore
    }

    private var interactionObserver: MascotInteractionObserver? {
        requiredControlContext.interactionObserver
    }

    var overlayPresentationSurface: OverlayPresentationSurface {
        ensurePresentationCoordinator()
    }

    var mascotOverlayRuntimeSurface: MascotOverlayRuntimeSurface {
        ensureRuntimeControlCoordinator()
    }

    var mascotOverlayPlacementSurface: MascotOverlayPlacementSurface {
        ensureMovementCoordinator()
    }

    private var activeExpandedPanel: NSPanel? {
        presentationCoordinator?.expandedPanel
    }

    private var activeNativeStatsFrame: NSRect? {
        guard isOverlayActive,
              displayState.isStatsVisible,
              !displayState.isStatsAutoHidden else {
            return nil
        }
        if let hostFrame = visibleFrame(
            of: mascotPanelSet?.overlayHostPanel
        ) {
            return MascotOverlayGeometry.statsScreenFrame(
                hostFrame: hostFrame,
                statsHeight: displayState.statsContentSize.height
            )
        }
        guard let mascotFrame = panel?.frame else { return nil }
        return MascotOverlayPanelLayoutPolicy.statsRect(
            mascotRect: mascotFrame,
            fittingSize: displayState.statsContentSize
        )
    }

    private var isExpandedPresentationActive: Bool {
        presentationCoordinator?.isExpandedInteractionActive ?? false
    }

    private func ensurePresentationCoordinator() -> OverlayPresentationCoordinator {
        if let presentationCoordinator {
            return presentationCoordinator
        }
        let coordinator = OverlayPresentationCoordinator(
            controlContext: requiredControlContext,
            host: self,
            expandedPresenter: OverlayExpandedRequestPresenter()
        )
        presentationCoordinator = coordinator
        return coordinator
    }

    private func ensureMovementCoordinator() -> MascotOverlayMovementCoordinator {
        if let movementCoordinator {
            return movementCoordinator
        }
        let coordinator = MascotOverlayMovementCoordinator(
            panel: { [weak self] in self?.panel },
            runtime: { [weak self] in self?.currentRuntime },
            currentSizePixels: { [weak self] in self?.currentSizePixels ?? OverlaySize.medium.rawValue },
            savePosition: { [weak self] in
                self?.saveMascotOrigin()
            },
            scheduleHUDReposition: { [weak self] in self?.scheduleHUDReposition() },
            notifyPlacementChanged: { [weak self] in self?.onMascotPlacementChangedForMaskoApps?() }
        )
        movementCoordinator = coordinator
        return coordinator
    }

    /// Takes the mascot off the desk. `clearConfig` also forgets the saved
    /// mascot, so the next launch does not restore it.
    private func teardown(clearConfig: Bool) {
        statsAutoHide?.reset()
        observerBag.removeAll()
        presentationCoordinator?.dismissExpandedRequest()
        presentationCoordinator?.dismissSessionSwitcher()
        permissionInputCoordinator?.removeHandlers()
        // Snooze, close and mode switches stop the player for good; waking
        // builds a new one from the cached files.
        destroyPlayerOverlay()
        mascotPanelSet?.close()
        mascotPanelSet = nil
        currentRuntime?.tearDown()
        currentConfig = nil
        currentRuntime = nil
        movementCoordinator?.stopPhysics()
        isOverlayActive = false
        AnalyticsService.shared.stopMascotVisibility(reason: "overlay_inactive")
        ensureActivationEffectsCoordinator().runtimeDidTeardown()
        if clearConfig {
            Self.preferences.clearOverlayRestoreState()
        }
    }

    private func ensureModeLifecycleCoordinator() -> MascotOverlayModeLifecycleCoordinator {
        if let modeLifecycleCoordinator {
            return modeLifecycleCoordinator
        }
        let coordinator = MascotOverlayModeLifecycleCoordinator(host: self)
        modeLifecycleCoordinator = coordinator
        return coordinator
    }

    private func ensureSnoozeCoordinator() -> MascotOverlaySnoozeCoordinator {
        if let snoozeCoordinator {
            return snoozeCoordinator
        }
        let coordinator = MascotOverlaySnoozeCoordinator(
            isActive: { [weak self] in self?.isOverlayActive ?? false },
            isEnabled: { [weak self] in self?.isOverlayEnabled ?? false },
            currentConfig: { [weak self] in self?.currentConfig },
            showToast: { [weak self] minutes in
                guard let self, let panel else { return }
                snoozeToastPresenter.show(minutes: minutes, attachedTo: panel)
            },
            hideOverlay: { [weak self] clearConfig in
                self?.teardown(clearConfig: clearConfig)
            },
            showConfigOverlay: { [weak self] config in
                self?.showOverlayWithConfig(config, reason: "snooze_restore")
            }
        )
        snoozeCoordinator = coordinator
        return coordinator
    }

    private func ensurePermissionInputCoordinator() -> MascotPermissionInputCoordinator {
        if let permissionInputCoordinator {
            return permissionInputCoordinator
        }
        let coordinator = MascotPermissionInputCoordinator(surface: controlInteractionSurface)
        permissionInputCoordinator = coordinator
        return coordinator
    }

    private func ensurePermissionPanelLifecycleCoordinator() -> MascotPermissionPanelLifecycleCoordinator {
        if let permissionPanelLifecycleCoordinator {
            return permissionPanelLifecycleCoordinator
        }
        let coordinator = MascotPermissionPanelLifecycleCoordinator(
            host: self,
            inputCoordinator: ensurePermissionInputCoordinator()
        )
        permissionPanelLifecycleCoordinator = coordinator
        return coordinator
    }

    private func ensureStatsAutoHide() -> MascotStatsAutoHide {
        if let statsAutoHide {
            return statsAutoHide
        }
        // The idle stats pill always auto-hides when no session works; this
        // is intentionally not user-configurable.
        let autoHide = MascotStatsAutoHide(
            displayState: displayState,
            isOverlayActive: { [weak self] in
                self?.isOverlayActive ?? false
            }
        )
        statsAutoHide = autoHide
        return autoHide
    }

    private func ensureHUDLayout() -> MascotHUDLayout {
        if let hudLayout {
            return hudLayout
        }
        let layout = MascotHUDLayout(host: self, preferences: Self.preferences)
        hudLayout = layout
        return layout
    }

    private func ensureObserverCoordinator() -> MascotOverlayObserverCoordinator {
        if let observerCoordinator {
            return observerCoordinator
        }
        let coordinator = MascotOverlayObserverCoordinator(
            savePosition: { [weak self] in
                self?.saveMascotOrigin()
            },
            currentScreen: { [weak self] in self?.panel?.screen },
            redelegatePanels: { [weak self] screen in self?.ensurePanelRoutingCoordinator().redelegatePanels(to: screen) },
            reassertPanels: { [weak self] in self?.ensurePanelRoutingCoordinator().reassertPanels() },
            scheduleHUDReposition: { [weak self] in self?.scheduleHUDReposition() },
            refreshPhysicsBounds: { [weak self] in self?.movementCoordinator?.refreshScreenBounds() },
            notifyPlacementChanged: { [weak self] in self?.onMascotPlacementChangedForMaskoApps?() },
            observerBag: observerBag
        )
        observerCoordinator = coordinator
        return coordinator
    }

    private func ensurePanelInteractionCoordinator() -> MascotOverlayPanelInteractionCoordinator {
        if let panelInteractionCoordinator {
            return panelInteractionCoordinator
        }
        let coordinator = MascotOverlayPanelInteractionCoordinator(
            openQuickActions: { [weak self] _ in
                self?.toggleQuickActionsFromRightClick()
            },
            installOriginProvider: { [weak self] provider in self?.interactionObserver?.originProvider = provider },
            installHoverContextProvider: { [weak self] provider in
                self?.interactionObserver?.hoverContextProvider = provider
            },
            beginMovementDrag: { [weak self] in self?.ensureMovementCoordinator().beginDrag() },
            notifyDragBegan: { [weak self] in self?.interactionObserver?.dragBegan() },
            endMovementDrag: { [weak self] origin, intent in
                self?.ensureMovementCoordinator().endDrag(at: origin, releaseIntent: intent)
            },
            notifyDragEnded: { [weak self] origin in
                let releaseIntent = self?.interactionObserver?.dragEnded(at: origin) ?? .place
                self?.onMascotPlacementChangedForMaskoApps?()
                return releaseIntent
            },
            notifyMouseDownRejected: { [weak self] in self?.interactionObserver?.mouseDownRejected() }
        )
        panelInteractionCoordinator = coordinator
        return coordinator
    }

    private func ensureActivationEffectsCoordinator() -> MascotOverlayActivationEffectsCoordinator {
        if let activationEffectsCoordinator {
            return activationEffectsCoordinator
        }
        let coordinator = MascotOverlayActivationEffectsCoordinator(
            persistentMascotIdentity: { [weak self] config in
                self?.persistentMascotAnalyticsIdentity?(config)
            },
            persistConfig: { data in
                OverlayManager.preferences.overlayConfigData = data
            }
        )
        activationEffectsCoordinator = coordinator
        return coordinator
    }

    private func ensurePanelInstallCoordinator() -> MascotOverlayPanelInstallCoordinator {
        if let panelInstallCoordinator {
            return panelInstallCoordinator
        }
        let coordinator = MascotOverlayPanelInstallCoordinator(
            delegateWindow: { [weak self] panel in
                SkyLightOperator.shared.delegateWindow(panel)
            }
        )
        panelInstallCoordinator = coordinator
        return coordinator
    }

    /// Saves where the mascot panel is, for the next launch.
    private func saveMascotOrigin() {
        guard let panel else { return }
        let origin = panel.frame.origin
        #if DEBUG
        PerfMonitor.shared.measure(.savePosition, threshold: 8) {
            Self.preferences.saveOrigin(origin)
        }
        #else
        Self.preferences.saveOrigin(origin)
        #endif
    }

    /// The visible frame of the mascot's display, else the main display's.
    private var mascotVisibleFrame: NSRect {
        panel?.screen?.visibleFrame ?? MascotOverlayStartupPolicy.visibleFrame(containing: nil)
    }

    private func ensurePanelRoutingCoordinator() -> MascotOverlayPanelRoutingCoordinator {
        if let panelRoutingCoordinator {
            return panelRoutingCoordinator
        }
        let coordinator = MascotOverlayPanelRoutingCoordinator(
            panelSet: { [weak self] in self?.mascotPanelSet },
            additionalAppearancePanels: { [weak self] in
                guard let self else { return [] }
                return [self.activeExpandedPanel]
            },
            expandedPanel: { [weak self] in self?.activeExpandedPanel },
            isExpandedPresentationActive: { [weak self] in self?.isExpandedPresentationActive ?? false }
        )
        panelRoutingCoordinator = coordinator
        return coordinator
    }

    func applySurfaceDecisions(_ decisions: [MaskoSurfaceParticipantDecision]) {
        installedControlContext?.overlayStore.applySurfaceDecisions(decisions)
        snoozeToastPresenter.applySurfaceDecisions(decisions)
        presentationCoordinator?.setExpandedRequestVisible(
            installedControlContext?.surfaceDecisionStore.isVisible(
                ControlInteractionSurface.interactionSurfaceDefinition.id
            ) == true
        )
    }


    private func ensureRuntimeControlCoordinator() -> MascotOverlayRuntimeControlCoordinator {
        if let runtimeControlCoordinator {
            return runtimeControlCoordinator
        }
        let coordinator = MascotOverlayRuntimeControlCoordinator(
            runtime: { [weak self] in self?.currentRuntime },
            config: { [weak self] in self?.currentConfig },
            isAnySessionWorking: { [weak self] in self?.controlSessionSurface.isAnySessionWorking ?? false },
            updateAutoHide: { [weak self] isWorking in self?.updateAutoHideState(isWorking: isWorking) }
        )
        runtimeControlCoordinator = coordinator
        return coordinator
    }

    private func ensureLaunchCommitter() -> MascotLaunchCommitter {
        if let launchCommitter {
            return launchCommitter
        }
        let coordinator = MascotLaunchCommitter(
            setPanelSet: { [weak self] panelSet in
                self?.mascotPanelSet = panelSet
            },
            markActive: { [weak self] in
                guard let self else { return }
                self.isOverlayActive = true
                if let config = self.currentConfig {
                    AnalyticsService.shared.startMascotVisibility(
                        name: config.name,
                        reason: "overlay_active"
                    )
                }
            },
            applyAppearance: { [weak self] in self?.applyAppearanceToAllPanels() },
            markActivated: {
                OverlayManager.preferences.markMascotActivated()
            },
            installObservers: { [weak self] panel, includesHUDReposition in
                self?.ensureObserverCoordinator().install(
                    for: panel,
                    includesHUDReposition: includesHUDReposition
                )
            },
            scheduleRepair: { [weak self] panel in
                // Next tick: the panel's frame settles after the commit.
                DispatchQueue.main.async {
                    Task { @MainActor [weak self, weak panel] in
                        guard let self, let panel else { return }
                        self.ensureMovementCoordinator().repairPanelIfNeeded(panel)
                    }
                }
            }
        )
        launchCommitter = coordinator
        return coordinator
    }

    private func ensurePanelBuilder() -> MascotPanelBuilder {
        if let panelBuilder {
            return panelBuilder
        }
        let builder = MascotPanelBuilder()
        panelBuilder = builder
        return builder
    }

    private func mascotLauncher() -> MascotLauncher {
        if let cachedMascotLauncher {
            return cachedMascotLauncher
        }
        let launcher = MascotLauncher(
            surface: self,
            panelBuilder: ensurePanelBuilder(),
            startingShell: MascotStartingShell(),
            didCommitRuntime: { [weak self] config in
                self?.ensureActivationEffectsCoordinator().runtimeDidCommit(config: config)
                self?.onPersistentMascotRuntimeCommitted?(config)
            },
            resizeState: resizeState,
            displayState: displayState,
            panelInstallCoordinator: ensurePanelInstallCoordinator(),
            panelInteractionCoordinator: ensurePanelInteractionCoordinator(),
            hudLayout: ensureHUDLayout(),
            permissionPanelLifecycleCoordinator: ensurePermissionPanelLifecycleCoordinator()
        )
        cachedMascotLauncher = launcher
        return launcher
    }

    /// The panel's player stage when the mascot panel shows it, so a release
    /// update or a switch can play the new player under the old one; a new
    /// stage otherwise.
    func playerOverlayModel() -> (model: MascotPlayerOverlayModel, isInstalled: Bool) {
        if let model = installedPlayerOverlayModel, let panel, model.stage.window === panel {
            return (model, true)
        }
        destroyPlayerOverlay()
        let model = MascotPlayerOverlayModel()
        installedPlayerOverlayModel = model
        return (model, false)
    }

    private func destroyPlayerOverlay() {
        installedPlayerOverlayModel?.destroy()
        installedPlayerOverlayModel = nil
    }

    /// Connects a committed player to the arbiter and the app. It gets the
    /// values the arbiter holds now, so it starts in the pose of the moment.
    private func attachRuntime(_ runtime: MascotPlayerRuntime) {
        runtime.onReactionFinished = { [weak self] requestIds in
            self?.onMascotReactionsFinished?(requestIds)
        }
        runtime.onNewRelease = { [weak self] in
            self?.onMascotReleaseAvailable?()
        }
        ensureRuntimeControlCoordinator().runtimeDidAttach(runtime)
    }

    private func reusableMascotPanelSet() -> MascotOverlayPanelSet? {
        guard let panelSet = mascotPanelSet,
              panelSet.mascotPanel != nil,
              panelSet.permissionPanel != nil else {
            return nil
        }
        return panelSet
    }

    private func prepareRuntimeSwap() {
        statsAutoHide?.reset()
        observerBag.removeAll()
        presentationCoordinator?.dismissExpandedRequest()
        presentationCoordinator?.dismissSessionSwitcher()
        permissionInputCoordinator?.removeHandlers()
        movementCoordinator?.stopPhysics()
        panel?.onMascotPlacementFrameChanged = nil
        // A player stays on screen until the next one shows its first frame.
        currentRuntime?.tearDown()
        currentRuntime = nil
    }

    /// A right-click on the mascot or its stats pill toggles the quick
    /// actions dial, through the same open path as the double tap,
    /// reported as `right_click`. With the dial open, it closes it.
    private func toggleQuickActionsFromRightClick() {
        if requiredControlContext.appMenuStore.isActive {
            hotkeyManager.onSurfaceCommand?(.exit)
            return
        }
        if let openRequest = requiredControlContext.appMenuStore.onOpenRequest {
            openRequest(.rightClick)
        } else {
            hotkeyManager.onAppMenuOpen?()
        }
    }

    /// Reposition the mascot panel based on a high-level placement preference.
    ///
    /// App-originated placement enters through `MascotContext.place` and
    /// then this control surface. The overlay resolves the preference against
    /// the active screen; ``PhysicsEngine`` owns the actual position update.
    ///
    /// - Parameters:
    ///   - preference: Spatial intent, e.g. `.topRight` or `.stayVisible`.
    ///   - animated: Animate the transition. Default `true`.
    /// Moves the mascot for agents (walk, glide, point).
    var director: MascotDirector {
        if let directorStorage { return directorStorage }
        let made = MascotDirector(
            frame: { [weak self] in self?.panel?.frame },
            // The player's own canvas, so the director walks by the release that plays.
            config: { [weak self] in self?.currentPlayerRuntime?.prepared.config ?? self?.currentConfig },
            glide: { [weak self] origin, duration in
                self?.ensureMovementCoordinator().glide(toOrigin: origin, duration: duration)
            },
            setInput: { [weak self] name, value, speed in self?.onDirectorInput?(name, value, speed) },
            pose: { [weak self] in self?.currentPlayerRuntime?.currentPose }
        )
        directorStorage = made
        return made
    }

    private var motionDebugStorage: MotionDebugOverlay?

    /// Shows or hides the motion debug view over the mascot.
    func setMotionDebug(_ shown: Bool) {
        if !shown {
            motionDebugStorage?.hide()
            motionDebugStorage = nil
            return
        }
        if motionDebugStorage == nil {
            motionDebugStorage = MotionDebugOverlay(
                mascotFrame: { [weak self] in self?.panel?.frame },
                clock: { [weak self] in self?.currentPlayerRuntime?.clipClock },
                fit: { [weak self] in self?.directorStorage?.lastFit }
            )
        }
        motionDebugStorage?.show()
    }

    func placeMascot(_ preference: MascotPlacementPreference, animated: Bool = true) {
        ensureMovementCoordinator().placeMascot(preference, animated: animated)
    }

    var currentSizePixels: Int {
        get {
            resizeState.sizePixels
        }
        set {
            resizeState.setPersistentSize(newValue)
            // The stats/radial host is an AppKit child window. Resizing the
            // parent asynchronously while also assigning the child's absolute
            // final frame lets AppKit apply the parent's animated delta a
            // second time, which slowly moves the stats pill away from the
            // mascot. Commit the related window frames atomically.
            ensureHUDLayout().resizeMascot(to: newValue, animated: false)
            syncOverlayHostPanelToMascot()
            onMascotPlacementChangedForMaskoApps?()
        }
    }

    /// Keep the shared overlay-host panel (radial menu / breathing dial) sized
    /// to and centered on the mascot as it resizes, so the ring keeps wrapping
    /// the mascot instead of staying at its build-time size. The SwiftUI ring
    /// inside recomputes from `resizeState`; this resizes the host WINDOW to
    /// match so the grown ring is not clipped or off-center.
    private func syncOverlayHostPanelToMascot() {
        guard let panelSet = mascotPanelSet,
              let mascotPanel = panelSet.mascotPanel,
              let hostPanel = panelSet.overlayHostPanel else { return }
        let rect = MascotOverlayGeometry.hostFrame(mascotFrame: mascotPanel.frame).integral
        guard hostPanel.frame != rect else { return }
        hostPanel.setFrame(rect, display: true, animate: false)
    }

    /// The host is a child window, so AppKit moves it with the mascot, but a
    /// resize that changes the mascot's origin can leave it offset (the stats
    /// pill and dial then sit beside the mascot, not above and around it).
    /// Re-center it after every move or resize of the mascot window.
    private func observeMascotFrameForOverlayHost() {
        for observer in mascotFrameObservers { NotificationCenter.default.removeObserver(observer) }
        mascotFrameObservers = []
        guard let panel else { return }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            mascotFrameObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncOverlayHostPanelToMascot() }
                // A grab or release resizes the mascot and then puts its
                // child windows back where they were, host included
                // (`OverlayPanel.setPresentationFrame`), which undoes the sync
                // above. Center it again once that has run.
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.syncOverlayHostPanelToMascot() }
                }
            })
        }
        syncOverlayHostPanelToMascot()
    }

    /// Quick actions > Size: show the drag handle on the mascot next to the
    /// preset sizes. Each drag resizes live and saves the size at release.
    /// The handle hides when a preset is picked or after a few seconds
    /// without a drag; the mascot can still be moved while it shows.
    func showMascotResizeHandle() {
        resizeState.startResizeMode()
        wireResizeHandle()
        scheduleResizeHandleHide()
    }

    func stopMascotResizeMode() {
        resizeHandleHideTask?.cancel()
        resizeHandleHideTask = nil
        resizeState.stopResizeMode()
        panel?.setResizeHandleHitTestingEnabled(false)
    }

    private func scheduleResizeHandleHide() {
        resizeHandleHideTask?.cancel()
        resizeHandleHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.resizeHandleIdleSeconds))
            guard !Task.isCancelled else { return }
            self?.stopMascotResizeMode()
        }
    }

    /// Route the current mascot panel's handle drag here. Runs again on
    /// every launch so a replaced panel keeps the handle working.
    private func wireResizeHandle() {
        guard let panel else { return }
        // No hide while the handle is held: the timer restarts at release.
        panel.onResizeDragBegan = { [weak self] in
            self?.resizeHandleHideTask?.cancel()
        }
        panel.onResizeDrag = { [weak self] pixels in
            guard let self else { return }
            self.resizeState.setLiveSize(pixels)
            self.ensureHUDLayout().resizeMascotLive(to: pixels)
            self.syncOverlayHostPanelToMascot()
        }
        panel.onResizeDragEnd = { [weak self] pixels in
            self?.currentSizePixels = pixels
            self?.scheduleResizeHandleHide()
        }
        panel.setResizeHandleHitTestingEnabled(resizeState.isResizeModeEnabled)
    }

    /// Show overlay using a canvas config with a full state machine.
    /// Creates two panels: mascot (fixed) + HUD (child, above).
    func showOverlayWithConfig(
        _ config: MaskoAnimationConfig,
        reason: String = "unspecified"
    ) {
        var timelineDetails = MaskoDeveloperTimeline.details(
            lifecycleLogFields(incomingConfig: config, reason: reason)
        )
        timelineDetails["name"] = .string("persistent_show_requested")
        MaskoDeveloperTimeline.shared.emit(
            .mascotOverlayLifecycleEvent,
            source: "overlay-manager",
            level: .detail,
            reason: reason,
            details: timelineDetails
        )
        mascotLauncher().launchPersistent(config, reason: reason)
    }

    func updatePersistentOverlayConfig(_ config: MaskoAnimationConfig) {
        let upgradedConfig = MascotConfigUpgrader.upgrade(config)
        currentConfig = upgradedConfig
        if let data = try? JSONEncoder().encode(upgradedConfig) {
            Self.preferences.overlayConfigData = data
        }
    }

    private func lifecycleLogFields(incomingConfig: MaskoAnimationConfig, reason: String) -> [String: Any] {
        var fields: [String: Any] = [
            "reason": reason,
            "overlay_active": isOverlayActive,
            "overlay_enabled": isOverlayEnabled,
            "incoming_config_name": incomingConfig.name,
            "incoming_initial_node": incomingConfig.initialNode,
            "incoming_node_count": incomingConfig.nodes.count,
            "incoming_edge_count": incomingConfig.edges.count,
        ]
        if let currentConfig {
            fields["current_config_name"] = currentConfig.name
            fields["current_initial_node"] = currentConfig.initialNode
            fields["current_node_count"] = currentConfig.nodes.count
            fields["current_edge_count"] = currentConfig.edges.count
            fields["same_config_shape"] = currentConfig.name == incomingConfig.name
                && currentConfig.initialNode == incomingConfig.initialNode
                && currentConfig.nodes.count == incomingConfig.nodes.count
                && currentConfig.edges.count == incomingConfig.edges.count
        } else {
            fields["same_config_shape"] = false
        }
        return fields
    }

    func replacePersistentMascotRestoreConfig(_ config: MaskoAnimationConfig) {
        let upgradedConfig = MascotConfigUpgrader.upgrade(config)
        if let data = try? JSONEncoder().encode(upgradedConfig) {
            Self.preferences.overlayConfigData = data
        }
    }

    func clearPersistentMascotRestoreState() {
        if isOverlayActive {
            teardown(clearConfig: true)
        } else {
            currentConfig = nil
            currentRuntime?.tearDown()
            currentRuntime = nil
            Self.preferences.clearOverlayRestoreState()
        }
    }

    /// A sign-out or an account switch: the old account's mascot leaves the
    /// desk, and the next account restores or picks its own.
    func resetMascotStateForAccountChange() {
        teardown(clearConfig: true)
        Self.preferences.clearMascotRestoreState()
    }

    // MARK: - Auto-Hide (no active sessions)

    private func updateAutoHideState(isWorking: Bool) {
        ensureStatsAutoHide().refresh(isWorking: isWorking, delay: autoHideDelay)
    }

    /// Temporarily hide the overlay and restore it after the given duration.
    /// Pass `minutes: 0` for indefinite snooze (until manually woken).
    func snooze(minutes: Int) {
        ensureSnoozeCoordinator().snooze(minutes: minutes)
    }

    /// Disable the mascot overlay (notification-only mode).
    /// Hides the mascot panel until the overlay is enabled again.
    func disableOverlay() {
        ensureModeLifecycleCoordinator().disableOverlay()
    }

    /// Re-enable the mascot overlay.
    func enableOverlay() {
        ensureModeLifecycleCoordinator().enableOverlay()
    }

    /// Restore overlay from previous session
    func restoreIfNeeded() {
        ensureModeLifecycleCoordinator().restoreIfNeeded()
    }

    /// Pin all routed overlay panels to the deliberate work appearance.
    /// Overlays never follow the system appearance. Toast cards force the
    /// Canson color scheme, and the snooze notice panel pins the same native
    /// appearance while still taking visibility from the surface arbiter.
    func applyAppearanceToAllPanels() {
        ensurePanelRoutingCoordinator().applyAppearance(NSAppearance.maskoOverlay)
    }

    /// Coalesced HUD reposition, see `MascotHUDLayout.scheduleReposition`.
    private func scheduleHUDReposition() {
        ensureHUDLayout().scheduleReposition()
    }

}

// MARK: - Hosts for the overlay coordinators

// OverlayManager is the one production host of each coordinator below. The
// host protocols stay so the coordinators can be tested with small fakes.

extension OverlayManager: MascotHUDLayoutHost {
    var mascotFrameForHUD: NSRect? {
        panel?.frame
    }

    var statsFrameForPermissionHUD: NSRect? {
        activeNativeStatsFrame
    }

    var hasMascotPermissionPanelForHUD: Bool {
        permissionPanel != nil
    }

    var isExpandedPresentationActiveForPermissionHUD: Bool {
        isExpandedPresentationActive
    }

    var permissionScreenFrameForHUD: NSRect {
        mascotVisibleFrame
    }

    func setMascotFrameForHUD(_ frame: NSRect, animated: Bool) {
        guard let panel else { return }
        Self.setPixelAlignedFrame(frame, on: panel, animated: animated)
    }

    func setPermissionPanelFrameForHUD(_ frame: NSRect) {
        guard let permissionPanel else { return }
        Self.setPixelAlignedFrame(frame, on: permissionPanel, animated: false)
    }

    func syncMascotRuntimeAfterResize(side: CGFloat, origin: CGPoint) {
        ensureMovementCoordinator().syncAfterResize(side: side, origin: origin)
    }

    func syncMascotDebugInsetsAfterResize() {
        ensureMovementCoordinator().syncDebugInsetsAfterResize()
    }

    /// Whole-point frames keep the panels from shimmering, and skipping an
    /// unchanged frame avoids a SwiftUI layout pass.
    private static func setPixelAlignedFrame(_ frame: NSRect, on panel: NSPanel, animated: Bool) {
        let frame = NSRect(
            x: frame.origin.x.rounded(),
            y: frame.origin.y.rounded(),
            width: frame.size.width.rounded(),
            height: frame.size.height.rounded()
        )
        guard panel.frame != frame else { return }

        #if DEBUG
        PerfMonitor.shared.measure(.setFrame, threshold: 16) {
            panel.setFrame(frame, display: true, animate: animated)
        }
        #else
        panel.setFrame(frame, display: true, animate: animated)
        #endif
    }
}

extension OverlayManager: OverlayPresentationCoordinatorHost {
    var presentationHostVisibleFrame: NSRect {
        mascotVisibleFrame
    }

    func orderPresentationPermissionPanelFront() {
        permissionPanel?.orderFrontRegardless()
        // The quick actions dial (key only while open) stays above a toast
        // that arrives under it, or its chips would stop taking clicks.
        if let host = mascotPanelSet?.overlayHostPanel, host.isKeyWindow {
            host.orderFrontRegardless()
        }
    }

    func repositionPresentationHUD() {
        scheduleHUDReposition()
    }

    func surfaceParticipationChanged() {
        onSurfaceParticipationChanged?()
    }

    func delegatePresentationWindow(_ panel: NSPanel) {
        SkyLightOperator.shared.delegateWindow(panel)
    }
}

extension OverlayManager: MascotOverlayModeLifecycleHost {
    var isAnySessionWorkingForModeRestore: Bool {
        controlSessionSurface.isAnySessionWorking
    }

    func setMascotOverlayEnabledForModeLifecycle(_ enabled: Bool) {
        isOverlayEnabled = enabled
    }

    func cancelSnoozeForModeLifecycle() {
        ensureSnoozeCoordinator().cancelSnooze()
    }

    func persistCurrentMascotOriginForModeSwitch() {
        saveMascotOrigin()
    }

    func teardownMascotForModeSwitch(clearConfig: Bool) {
        mascotLauncher().cancel()
        teardown(clearConfig: clearConfig)
    }

    func showConfigOverlayForModeLifecycle(_ config: MaskoAnimationConfig) {
        showOverlayWithConfig(config, reason: "mode_lifecycle")
    }

    func updateAutoHideAfterModeRestore(isWorking: Bool) {
        updateAutoHideState(isWorking: isWorking)
    }

    func restoreSnoozedOverlayForModeLifecycle(config: MaskoAnimationConfig?) -> Bool {
        ensureSnoozeCoordinator().restoreIfNeeded(config: config)
    }
}

extension OverlayManager: MascotPermissionPanelLifecycleHost {
    var permissionPanelForLifecycle: NSPanel? {
        permissionPanel
    }

    var activeRequestIDsForLifecycle: Set<UUID> {
        controlInteractionSurface.activeRequestIds
    }

    func focusPermissionPanelForLifecycle(_ panel: NSPanel) {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()
    }

    func schedulePermissionPanelLifecycleReposition() {
        scheduleHUDReposition()
    }

    func dismissResolvedExpandedRequestForLifecycle(activeRequestIds: Set<UUID>) {
        presentationCoordinator?.dismissIfExpandedRequestResolved(activeRequestIds: activeRequestIds)
    }
}

extension OverlayManager: MascotLaunchSurface {
    var isEnabled: Bool {
        isOverlayEnabled
    }

    var sizePixels: Int {
        currentSizePixels
    }

    var controlContext: OverlayControlContext {
        requiredControlContext
    }

    func context(sidePixels: Int) -> MascotOverlayConstructionContext {
        if let panel {
            let origin = panel.frame.origin
            return MascotOverlayConstructionContext(
                saved: MascotOverlayConstructionSpec.SavedPreferences(
                    sidePixels: sidePixels,
                    savedOrigin: origin,
                    savedOpacity: Self.preferences.storedOpacity,
                    hasSavedOrigin: true
                ),
                screenFrame: panel.screen?.visibleFrame
                    ?? MascotOverlayStartupPolicy.visibleFrame(containing: origin)
            )
        }
        let saved = MascotOverlayConstructionSpec.SavedPreferences(
            sidePixels: sidePixels,
            savedOrigin: Self.preferences.savedOrigin,
            savedOpacity: Self.preferences.storedOpacity,
            hasSavedOrigin: Self.preferences.hasSavedOrigin
        )
        return MascotOverlayConstructionContext(
            saved: saved,
            screenFrame: MascotOverlayStartupPolicy.visibleFrame(
                containing: saved.hasSavedOrigin ? saved.savedOrigin : nil
            )
        )
    }

    func reusablePanelSet() -> MascotOverlayPanelSet? {
        reusableMascotPanelSet()
    }

    func prepareReplacement() {
        ensureSnoozeCoordinator().cancelSnooze()
        if reusableMascotPanelSet() != nil {
            prepareRuntimeSwap()
        } else {
            teardown(clearConfig: false)
        }
    }

    func reassert() {
        ensurePanelRoutingCoordinator().reassertPanels()
    }

    func commit(_ runtime: MascotLaunchCommit) {
        runtime.observerPanel.onMascotPlacementFrameChanged = { [weak self] in
            self?.onMascotPlacementChangedForMaskoApps?()
        }
        if let player = runtime.runtime {
            currentRuntime = player
            attachRuntime(player)
        }
        if let physicsEngine = runtime.physicsEngine {
            ensureMovementCoordinator().attachPhysicsEngine(physicsEngine)
        }
        ensureLaunchCommitter().commit(runtime)
        wireResizeHandle()
        observeMascotFrameForOverlayHost()
        // The anchor may have resolved while a reused panel's old
        // callback was detached. Reconcile once from the committed
        // runtime, then only explicit anchor changes reconcile later.
        onMascotPlacementChangedForMaskoApps?()
        updateAutoHideState(isWorking: controlSessionSurface.isAnySessionWorking)
    }

    func applyPosition(_ position: CGPoint) {
        ensureMovementCoordinator().applyPhysicsPosition(position)
    }

    func preparePersistentConfig(_ config: MaskoAnimationConfig) -> MaskoAnimationConfig {
        let upgradedConfig = MascotConfigUpgrader.upgrade(config)
        currentConfig = upgradedConfig
        ensureActivationEffectsCoordinator().preloadVideos(for: upgradedConfig)
        if let data = try? JSONEncoder().encode(upgradedConfig) {
            ensureActivationEffectsCoordinator().persistConfig(data)
        }
        return upgradedConfig
    }

    var currentPlayerRuntime: MascotPlayerRuntime? {
        guard isOverlayActive else { return nil }
        return currentRuntime
    }

    var currentMascotName: String? {
        guard currentRuntime != nil else { return nil }
        return currentConfig?.name
    }
}
