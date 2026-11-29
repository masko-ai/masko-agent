import AppKit
import Foundation
import SwiftUI

/// What a mascot launch builds: the player for a prepared release, on a
/// stage. `reusesContent` keeps the panel's player stage (a release update
/// or a switch in place), so the new player can wait under the old one
/// until its first frame.
struct MascotRuntimeRequest {
    let prepared: MascotPreparedDelivery
    let model: MascotPlayerOverlayModel
    let reusesContent: Bool

    static func player(
        _ prepared: MascotPreparedDelivery,
        _ model: MascotPlayerOverlayModel,
        reusesContent: Bool
    ) -> MascotRuntimeRequest {
        MascotRuntimeRequest(prepared: prepared, model: model, reusesContent: reusesContent)
    }

    var config: MaskoAnimationConfig { prepared.config }
}

/// The dependencies every mascot panel build uses, the same for each launch.
@MainActor
struct MascotPanelBuildInputs {
    let resizeState: MascotOverlayResizeState
    let displayState: MascotOverlayDisplayState
    let controlContext: OverlayControlContext
    let panelInstallCoordinator: MascotOverlayPanelInstallCoordinator
    let hudLayout: MascotHUDLayout
    let panelInteractionCoordinator: MascotOverlayPanelInteractionCoordinator
    let permissionPanelLifecycleCoordinator: MascotPermissionPanelLifecycleCoordinator
}

/// Builds the desk mascot's panels (the mascot, its permission bubble and
/// the shared overlay host) around a new player, or swaps a new player into
/// panels already on screen.
@MainActor
final class MascotPanelBuilder {
    struct Launch {
        let panelSet: MascotOverlayPanelSet
        let observerPanel: OverlayPanel
        let runtime: MascotPlayerRuntime
        let physicsEngine: PhysicsEngine
    }

    func build(
        request: MascotRuntimeRequest,
        context: MascotOverlayConstructionContext,
        currentMascotSize: @escaping () -> CGFloat,
        onPositionChanged: @escaping (CGPoint) -> Void,
        activationId: UUID,
        inputs: MascotPanelBuildInputs
    ) -> Launch {
        let displayState = inputs.displayState
        let controlContext = inputs.controlContext
        let panelInstallCoordinator = inputs.panelInstallCoordinator
        let config = request.config
        let mascotSpec = MascotOverlayConstructionSpec.mascotPanel(context: context)
        let mascotRect = mascotSpec.mascotRect
        displayState.setPresentation(config.presentation)
        displayState.updateMascotFacing(
            origin: mascotRect.origin,
            side: mascotRect.width
        )

        let hitTestSink = MascotPanelHitTestSink()
        let runtime = startRuntime(
            request,
            mascotRect: mascotRect,
            panelSize: CGFloat(context.saved.sidePixels),
            activationId: activationId,
            currentMascotSize: currentMascotSize,
            onPositionChanged: onPositionChanged,
            controlContext: controlContext,
            displayState: displayState,
            hitTestSink: hitTestSink
        )

        let mascotPanel = panelInstallCoordinator.install(
            content: mascotView(for: request, inputs: inputs),
            spec: MascotOverlayPanelInstallCoordinator.Spec(
                rect: mascotRect,
                opacity: mascotSpec.mascotOpacity
            )
        )
        hitTestSink.panel = mascotPanel

        let companionSpec = MascotOverlayConstructionSpec.companionPanels(
            context: context,
            statsFittingSize: MascotOverlayGeometry.defaultStatsFittingSize
        )

        inputs.panelInteractionCoordinator.wireMascotPanel(mascotPanel)
        wireFacingUpdatesDuringDrag(
            mascotPanel,
            displayState: displayState,
            currentMascotSize: currentMascotSize
        )

        let permissionPanel = panelInstallCoordinator.install(
            controller: makePermissionController(inputs: inputs),
            spec: MascotOverlayPanelInstallCoordinator.Spec(
                rect: companionSpec.permissionRect,
                isMovableByWindowBackground: false,
                parentPanel: mascotPanel,
                beforeShow: { [weak permissionPanelLifecycleCoordinator = inputs.permissionPanelLifecycleCoordinator] _ in
                    permissionPanelLifecycleCoordinator?.replaceHandlers(
                        onActiveRequestsChanged: .repositionAndDismissResolvedExpandedRequest
                    )
                }
            )
        )
        permissionPanel.allowsKeyboardFocus = true
        permissionPanel.commandSurfaceID = ControlInteractionSurface.interactionSurfaceDefinition.id
        permissionPanel.onKeyDown = { [weak permissionPanel, weak hotkeyManager = controlContext.hotkeyManager] event in
            guard let permissionPanel, let hotkeyManager else { return false }
            return hotkeyManager.handleLocalKeyDown(
                event,
                firstResponder: permissionPanel.firstResponder
            )
        }

        let overlayHostPanel = Self.installOverlayHostPanel(
            mascotRect: mascotRect,
            mascotPanel: mascotPanel,
            debugSource: runtime.runtime,
            inputs: inputs
        )
        // Right-click while the radial ring is open -> dismiss the ring and open
        // the context menu (the host only captures the mouse while the ring is up).
        inputs.panelInteractionCoordinator.wireOverlayHostPanel(overlayHostPanel)

        return Launch(
            panelSet: MascotOverlayPanelSet(
                mascotPanel: mascotPanel,
                permissionPanel: permissionPanel,
                overlayHostPanel: overlayHostPanel
            ),
            observerPanel: mascotPanel,
            runtime: runtime.runtime,
            physicsEngine: runtime.physicsEngine
        )
    }

    /// Starts the player with its physics, motion and hit-test wiring.
    private func startRuntime(
        _ request: MascotRuntimeRequest,
        mascotRect: NSRect,
        panelSize: CGFloat,
        activationId: UUID,
        currentMascotSize: @escaping () -> CGFloat,
        onPositionChanged: @escaping (CGPoint) -> Void,
        controlContext: OverlayControlContext,
        displayState: MascotOverlayDisplayState,
        hitTestSink: MascotPanelHitTestSink
    ) -> MascotPlayerRuntimeFactory.Runtime {
        MascotPlayerRuntimeFactory.start(
            prepared: request.prepared,
            model: request.model,
            activationId: activationId,
            mascotRect: mascotRect,
            panelSize: panelSize,
            currentMascotSize: currentMascotSize,
            onPositionChanged: { origin in
                displayState.updateMascotFacing(
                    origin: origin,
                    side: currentMascotSize()
                )
                onPositionChanged(origin)
            },
            mascotInputBus: controlContext.mascotInputBus,
            onMaskInsetsChanged: { [hitTestSink] region in
                hitTestSink.updateInteractionRegion(region)
            },
            onPlacementAnchorResolved: { [hitTestSink] region in
                hitTestSink.resolvePlacementAnchor(region)
            }
        )
    }

    /// The mascot panel's content: the player's view around its stage.
    private func mascotView(
        for request: MascotRuntimeRequest,
        inputs: MascotPanelBuildInputs
    ) -> AnyView {
        AnyView(MascotPlayerOverlayView(
            model: request.model,
            resizeState: inputs.resizeState,
            displayState: inputs.displayState,
            interactionObserver: inputs.controlContext.interactionObserver
        ))
    }

    /// The permission bubble's content, for a new panel or a reused one.
    private func makePermissionController(inputs: MascotPanelBuildInputs) -> TransparentHostingController<some View> {
        let controlContext = inputs.controlContext
        let permissionView = PermissionHUDView(
            config: inputs.hudLayout.resetConfig(),
            controlSurface: controlContext.controlInteractionSurface,
            mascotSpeechSurface: controlContext.mascotSpeechSurface,
            controlFocusSurface: controlContext.controlFocusSurface,
            surfaceDecisionStore: controlContext.surfaceDecisionStore,
            surfaceRehostingStore: controlContext.surfaceRehostingStore
        )
            .environment(controlContext.hotkeyManager)
            .environment(controlContext.sessionSwitcherStore)
            .environment(controlContext.overlayStore)
        let controller = TransparentHostingController(rootView: permissionView)
        controller.sizingOptions = []
        return controller
    }

    /// The shared overlay host's content: the stats pill and whichever
    /// `aroundMascot` overlay is on top.
    private static func makeHostContent(
        debugSource: any MascotDebugHUDSource,
        inputs: MascotPanelBuildInputs
    ) -> some View {
        let controlContext = inputs.controlContext
        return MascotOverlayHostView(
            resizeState: inputs.resizeState,
            debugSource: debugSource,
            controlInteractionSurface: controlContext.controlInteractionSurface,
            agentStatsChannel: controlContext.agentStatsChannel,
            controlFocusSurface: controlContext.controlFocusSurface,
            displayState: inputs.displayState,
            surfaceDecisionStore: controlContext.surfaceDecisionStore
        )
            .environment(controlContext.overlayStore)
            .environment(controlContext.appMenuStore)
    }

    private func wireFacingUpdatesDuringDrag(
        _ mascotPanel: OverlayPanel,
        displayState: MascotOverlayDisplayState,
        currentMascotSize: @escaping () -> CGFloat
    ) {
        mascotPanel.onDragMoved = { [weak displayState] origin in
            displayState?.updateMascotFacing(
                origin: origin,
                side: currentMascotSize()
            )
        }
    }

    /// Install the SHARED mascot-overlay host panel as a CHILD WINDOW of the
    /// mascot panel, centered on the mascot center. Child windows keep their
    /// offset to the parent automatically, so the host follows the mascot as it
    /// is dragged or repositioned. The single panel renders WHICHEVER
    /// `aroundMascot` overlay the `MascotOverlayStore` says is on top - the
    /// radial menu ring OR a native space surface (one panel,
    /// switched by the store). It is transparent and click-through when no
    /// overlay is active (the host renders nothing, so mouse events fall through
    /// to the panels below).
    private static func installOverlayHostPanel(
        mascotRect: NSRect,
        mascotPanel: OverlayPanel,
        debugSource: any MascotDebugHUDSource,
        inputs: MascotPanelBuildInputs
    ) -> OverlayPanel {
        let controlContext = inputs.controlContext
        let overlayStore = controlContext.overlayStore
        let displayState = inputs.displayState
        let rect = overlayHostRect(mascotRect: mascotRect)
        let panel = inputs.panelInstallCoordinator.install(
            content: makeHostContent(debugSource: debugSource, inputs: inputs),
            spec: MascotOverlayPanelInstallCoordinator.Spec(
                rect: rect,
                isMovableByWindowBackground: false,
                parentPanel: mascotPanel
            )
        )
        // Region pass-through is driven by the panel's own cursor tracker. With
        // no visible participant the host is fully click-through. The menu owns
        // its ring.
        let surfaceDecisionStore = controlContext.surfaceDecisionStore
        panel.allowsKeyboardFocus = true
        panel.commandSurfaceIDProvider = { [weak overlayStore, weak hotkeyManager = controlContext.hotkeyManager] in
            overlayStore?.commandRendererID
                ?? hotkeyManager?.activeSurfaceCommandID
        }
        panel.setSolidHitTest { [weak panel, weak overlayStore] point in
            guard let size = panel?.contentView?.bounds.size else { return false }
            let mascotSide = MascotOverlayGeometry.mascotSide(hostSize: size)
            if surfaceDecisionStore.isVisible(MascotOverlayDisplayState.statsSurfaceDefinition.id),
               displayState.isStatsVisible,
               !displayState.isStatsAutoHidden,
               displayState.statsAutoHideOpacity > 0.01,
               MascotOverlayGeometry.statsFrame(hostSize: size, mascotSide: mascotSide).contains(point) {
                return true
            }
            // The visible overlay is the menu ring: solid outside the mascot.
            guard overlayStore?.activeOverlays.isEmpty == false else { return false }
            return MascotOverlayGeometry.dialTakesClick(at: point, hostSize: size)
        }
        panel.onKeyDown = { [weak panel] event in
            guard let panel else { return false }
            return controlContext.hotkeyManager.handleLocalKeyDown(
                event,
                firstResponder: panel.firstResponder
            )
        }
        return panel
    }

    /// Centered-on-mascot rect for the shared overlay-host panel. The side
    /// scales with the mascot so the ring wraps it at any size (small or huge),
    /// staying in lockstep with the ring views via `MascotOverlayGeometry`.
    private static func overlayHostRect(mascotRect: NSRect) -> NSRect {
        MascotOverlayGeometry.hostFrame(mascotFrame: mascotRect)
    }

    func rebuild(
        in panelSet: MascotOverlayPanelSet,
        request: MascotRuntimeRequest,
        context: MascotOverlayConstructionContext,
        currentMascotSize: @escaping () -> CGFloat,
        onPositionChanged: @escaping (CGPoint) -> Void,
        activationId: UUID,
        inputs: MascotPanelBuildInputs
    ) -> Launch {
        let displayState = inputs.displayState
        let controlContext = inputs.controlContext
        guard let mascotPanel = panelSet.mascotPanel,
              let permissionPanel = panelSet.permissionPanel else {
            preconditionFailure("Mascot panel reuse requires mascot and permission panels")
        }

        let config = request.config
        let mascotRect = mascotPanel.frame
        let hitTestSink = MascotPanelHitTestSink(panel: mascotPanel)
        displayState.setPresentation(config.presentation)
        displayState.updateMascotFacing(
            origin: mascotRect.origin,
            side: mascotRect.width
        )
        let runtime = startRuntime(
            request,
            mascotRect: mascotRect,
            panelSize: mascotRect.width,
            activationId: activationId,
            currentMascotSize: currentMascotSize,
            onPositionChanged: onPositionChanged,
            controlContext: controlContext,
            displayState: displayState,
            hitTestSink: hitTestSink
        )

        // A reused stage is already in the panel: the old player stays on
        // screen until the new one's first frame.
        if !request.reusesContent {
            let mascotController = TransparentHostingController(rootView: mascotView(
                for: request,
                inputs: inputs
            ))
            mascotController.sizingOptions = []
            mascotPanel.contentView = mascotController.view
            mascotPanel.contentViewController = mascotController
        }

        let panelSpec = MascotOverlayConstructionSpec.companionPanels(
            saved: MascotOverlayConstructionSpec.SavedPreferences(
                sidePixels: Int(mascotRect.width),
                savedOrigin: mascotRect.origin,
                savedOpacity: Double(mascotPanel.alphaValue),
                // The reused panel's own origin, never a default.
                hasSavedOrigin: true
            ),
            screenFrame: context.screenFrame,
            statsFittingSize: MascotOverlayGeometry.defaultStatsFittingSize
        )
        inputs.panelInteractionCoordinator.wireMascotPanel(mascotPanel)
        wireFacingUpdatesDuringDrag(
            mascotPanel,
            displayState: displayState,
            currentMascotSize: currentMascotSize
        )

        let permissionController = makePermissionController(inputs: inputs)
        permissionPanel.contentView = permissionController.view
        permissionPanel.contentViewController = permissionController
        permissionPanel.setFrame(panelSpec.permissionRect, display: true, animate: false)
        inputs.permissionPanelLifecycleCoordinator.replaceHandlers(
            onActiveRequestsChanged: .repositionAndDismissResolvedExpandedRequest
        )

        // Rebuild reuses the panel set created by `build()`, which always
        // installs the shared overlay-host panel; refresh its content and
        // re-center it on the mascot. (If absent for any reason, the next full
        // build installs it.)
        if let overlayHostPanel = panelSet.overlayHostPanel {
            let hostController = TransparentHostingController(
                rootView: Self.makeHostContent(debugSource: runtime.runtime, inputs: inputs)
            )
            hostController.sizingOptions = []
            overlayHostPanel.contentView = hostController.view
            overlayHostPanel.contentViewController = hostController
            overlayHostPanel.setFrame(Self.overlayHostRect(mascotRect: mascotRect), display: true, animate: false)
        }

        return Launch(
            panelSet: panelSet,
            observerPanel: mascotPanel,
            runtime: runtime.runtime,
            physicsEngine: runtime.physicsEngine
        )
    }
}

@MainActor
final class MascotPanelHitTestSink {
    let runtimeID = UUID()
    weak var panel: OverlayPanel? {
        didSet {
            guard let panel else { return }
            panel.beginMascotRuntime(runtimeID)
            if hasInteractionRegion {
                panel.updateMascotHitTestRegion(
                    interactionRegion,
                    runtimeID: runtimeID
                )
            }
            if hasPlacementAnchor {
                panel.updateMascotPlacementAnchor(
                    placementAnchor,
                    runtimeID: runtimeID
                )
            }
        }
    }

    private var hasInteractionRegion = false
    private var interactionRegion: MascotPanelHitTestRegion?
    private var hasPlacementAnchor = false
    private var placementAnchor: MascotPanelHitTestRegion?

    init(panel: OverlayPanel? = nil) {
        self.panel = panel
        panel?.beginMascotRuntime(runtimeID)
    }

    func updateInteractionRegion(_ region: MascotPanelHitTestRegion?) {
        hasInteractionRegion = true
        interactionRegion = region
        panel?.updateMascotHitTestRegion(region, runtimeID: runtimeID)
    }

    func resolvePlacementAnchor(_ region: MascotPanelHitTestRegion?) {
        guard !hasPlacementAnchor else { return }
        hasPlacementAnchor = true
        placementAnchor = region
        panel?.updateMascotPlacementAnchor(region, runtimeID: runtimeID)
    }
}
