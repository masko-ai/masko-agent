import AppKit
import Foundation

@MainActor
protocol MascotPanelBuilding: AnyObject {
    func build(
        request: MascotRuntimeRequest,
        context: MascotOverlayConstructionContext,
        currentMascotSize: @escaping () -> CGFloat,
        onPositionChanged: @escaping (CGPoint) -> Void,
        activationId: UUID,
        inputs: MascotPanelBuildInputs
    ) -> MascotPanelBuilder.Launch

    func rebuild(
        in panelSet: MascotOverlayPanelSet,
        request: MascotRuntimeRequest,
        context: MascotOverlayConstructionContext,
        currentMascotSize: @escaping () -> CGFloat,
        onPositionChanged: @escaping (CGPoint) -> Void,
        activationId: UUID,
        inputs: MascotPanelBuildInputs
    ) -> MascotPanelBuilder.Launch
}

extension MascotPanelBuilder: MascotPanelBuilding {}

struct MascotLaunchCommit {
    let panelSet: MascotOverlayPanelSet
    let observerPanel: OverlayPanel
    let runtime: MascotPlayerRuntime?
    let physicsEngine: PhysicsEngine?
}

@MainActor
protocol MascotLaunchSurface: AnyObject {
    var isEnabled: Bool { get }
    var sizePixels: Int { get }
    var controlContext: OverlayControlContext { get }

    func context(sidePixels: Int) -> MascotOverlayConstructionContext
    func reusablePanelSet() -> MascotOverlayPanelSet?
    func prepareReplacement()
    func reassert()
    func commit(_ runtime: MascotLaunchCommit)
    func applyPosition(_ position: CGPoint)
    /// The player runtime on the desk now, if any.
    var currentPlayerRuntime: MascotPlayerRuntime? { get }
    /// The name of the mascot on the desk now, whatever plays it.
    var currentMascotName: String? { get }
    /// The player stage of the mascot panel: the one it shows when it shows
    /// one (`isInstalled`), else a new one.
    func playerOverlayModel() -> (model: MascotPlayerOverlayModel, isInstalled: Bool)
    /// Upgrades the config, makes it the current one, starts preloading its
    /// videos and saves it for the next launch. Returns the upgraded config.
    func preparePersistentConfig(_ config: MaskoAnimationConfig) -> MaskoAnimationConfig
}

@MainActor
final class MascotLauncher {
    typealias RuntimeCommitEffect = (MaskoAnimationConfig) -> Void
    typealias DeliveryResolution = @MainActor (MaskoAnimationConfig) -> MascotPlayableDelivery
    typealias DeliveryPreparation = @MainActor (
        MascotPlayableDelivery,
        VideoDownloadPriority,
        @escaping @Sendable (Double) -> Void
    ) async -> MascotPreparedDelivery

    /// Weak: the surface (OverlayManager) owns this launcher.
    private weak var surface: (any MascotLaunchSurface)?
    private let panelBuilder: any MascotPanelBuilding
    private let startingShell: MascotStartingShell
    private let didCommitRuntime: RuntimeCommitEffect
    private let resizeState: MascotOverlayResizeState
    private let displayState: MascotOverlayDisplayState
    private let panelInstallCoordinator: MascotOverlayPanelInstallCoordinator
    private let panelInteractionCoordinator: MascotOverlayPanelInteractionCoordinator
    private let hudLayout: MascotHUDLayout
    private let permissionPanelLifecycleCoordinator: MascotPermissionPanelLifecycleCoordinator
    private let hasMissingMedia: @MainActor (MascotPlayableDelivery) -> Bool
    private let resolveDelivery: DeliveryResolution
    private let prepareDelivery: DeliveryPreparation
    private var activeLaunchID = UUID()
    /// How long a new player may take to show its first frame before the
    /// card closes anyway. Its files are local, so this is a safety net.
    var firstFrameSafetyDelay: TimeInterval = 12

    init(
        surface: any MascotLaunchSurface,
        panelBuilder: any MascotPanelBuilding,
        startingShell: MascotStartingShell,
        didCommitRuntime: @escaping RuntimeCommitEffect = { _ in },
        resizeState: MascotOverlayResizeState,
        displayState: MascotOverlayDisplayState,
        panelInstallCoordinator: MascotOverlayPanelInstallCoordinator,
        panelInteractionCoordinator: MascotOverlayPanelInteractionCoordinator,
        hudLayout: MascotHUDLayout,
        permissionPanelLifecycleCoordinator: MascotPermissionPanelLifecycleCoordinator,
        resolveDelivery: @escaping DeliveryResolution = { MascotPlayableDelivery.resolve($0) },
        prepareDelivery: @escaping DeliveryPreparation = { playable, priority, progress in
            await MascotDeliveryPreparer.prepare(playable, priority: priority, progress: progress)
        },
        hasMissingMedia: @escaping @MainActor (MascotPlayableDelivery) -> Bool = { playable in
            !VideoCache.shared.missingMascotMedia(playable.document.mediaFiles).isEmpty
        }
    ) {
        self.hasMissingMedia = hasMissingMedia
        self.resolveDelivery = resolveDelivery
        self.prepareDelivery = prepareDelivery
        self.surface = surface
        self.panelBuilder = panelBuilder
        self.startingShell = startingShell
        self.didCommitRuntime = didCommitRuntime
        self.resizeState = resizeState
        self.displayState = displayState
        self.panelInstallCoordinator = panelInstallCoordinator
        self.panelInteractionCoordinator = panelInteractionCoordinator
        self.hudLayout = hudLayout
        self.permissionPanelLifecycleCoordinator = permissionPanelLifecycleCoordinator
    }

    func launchPersistent(_ config: MaskoAnimationConfig, reason: String = "unspecified") {
        guard let surface, surface.isEnabled else { return }
        launchPlayer(config, reason: reason)
    }

    // MARK: - The player

    /// Puts a mascot on the desk with `MaskoPlayer`:
    ///
    /// - the same release already playing keeps playing (the library check
    ///   every 30 minutes, a link refresh): no restart;
    /// - a new release of the mascot on the desk downloads while the current
    ///   one keeps playing, then swaps, with no card;
    /// - another mascot shows the "Getting {name} ready" card while its whole
    ///   media downloads, as at its first appearance.
    ///
    /// Relaunches and wakes from snooze find every file cached and start at
    /// once.
    private func launchPlayer(_ config: MaskoAnimationConfig, reason: String) {
        guard let surface else { return }
        let playable = resolveDelivery(config)
        let current = surface.currentPlayerRuntime
        if let current, !current.isFailedStart {
            let candidate = playable.prepared()
            if current.prepared.isSameRelease(as: candidate) {
                cancel()
                _ = surface.preparePersistentConfig(playable.config)
                current.adoptLinks(of: candidate)
                logPlayerLaunch("player_kept_same_release", config: playable.config, reason: reason, playable: playable)
                return
            }
        }

        let launchID = startLaunch()
        let isUpdate = current.map {
            $0.prepared.mascotKey == playable.mascotKey || $0.prepared.config.name == playable.config.name
        } ?? (surface.currentMascotName == playable.config.name)
        logPlayerLaunch(
            isUpdate ? "player_update_start" : "player_launch_start",
            config: playable.config,
            reason: reason,
            playable: playable
        )
        let context = surface.context(sidePixels: surface.sizePixels)
        let activationKey = "mascot-media:\(playable.mascotKey)"
        if !isUpdate {
            surface.prepareReplacement()
            startingShell.schedule(
                activationId: launchID,
                context: context,
                mascotName: playable.config.name,
                initialVideoKey: activationKey,
                hostedIn: surface.reusablePanelSet()?.mascotPanel,
                onPositionChanged: { [weak surface] position in
                    surface?.applyPosition(position)
                }
            )
        }

        // A stat per file: a relaunch or a wake finds everything cached and
        // never shows the card.
        let needsDownload = !isUpdate && hasMissingMedia(playable)
        if !isUpdate, !needsDownload {
            VideoPreparationActivityCenter.shared.reportActivation(
                id: launchID,
                key: activationKey,
                progress: .ready(cacheHit: true)
            )
        }
        Task { [weak self] in
            guard let self else { return }
            let progress: @Sendable (Double) -> Void = { fraction in
                guard needsDownload else { return }
                Task { @MainActor in
                    VideoPreparationActivityCenter.shared.reportActivation(
                        id: launchID,
                        key: activationKey,
                        progress: fraction >= 1
                            ? .ready(cacheHit: false)
                            : .downloading(receivedBytes: Int64(fraction * 1_000), expectedBytes: 1_000)
                    )
                }
            }
            let prepared = await prepareDelivery(playable, isUpdate ? .background : .foreground, progress)
            guard self.isCurrentLaunch(launchID) else { return }
            guard let surface = self.surface, surface.isEnabled else {
                self.startingShell.dismiss(activationId: launchID)
                return
            }
            if isUpdate {
                surface.prepareReplacement()
            }
            let preparedConfig = surface.preparePersistentConfig(playable.config)
            self.launchPlayerOverlay(
                prepared: prepared,
                config: preparedConfig,
                context: self.startingShell.contextAdjustedForShellDrag(context),
                reason: reason,
                activationId: launchID
            )
        }
    }

    private func launchPlayerOverlay(
        prepared: MascotPreparedDelivery,
        config: MaskoAnimationConfig,
        context: MascotOverlayConstructionContext,
        reason: String,
        activationId: UUID
    ) {
        guard let surface else { return }
        let sidePixels = surface.sizePixels
        let stage = surface.playerOverlayModel()
        let launch: MascotPanelBuilder.Launch
        if let panelSet = surface.reusablePanelSet() {
            launch = panelBuilder.rebuild(
                in: panelSet,
                request: .player(prepared, stage.model, reusesContent: stage.isInstalled),
                context: context,
                currentMascotSize: currentMascotSize(fallback: sidePixels),
                onPositionChanged: applyPosition,
                activationId: activationId,
                inputs: buildInputs(controlContext: surface.controlContext)
            )
        } else {
            launch = panelBuilder.build(
                request: .player(prepared, stage.model, reusesContent: false),
                context: context,
                currentMascotSize: currentMascotSize(fallback: sidePixels),
                onPositionChanged: applyPosition,
                activationId: activationId,
                inputs: buildInputs(controlContext: surface.controlContext)
            )
        }

        let runtime = launch.runtime
        runtime.onStartOutcome = { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .shown:
                self.startingShell.dismiss(activationId: activationId)
            case let .refused(code, detail):
                self.playerRefused(
                    config: config,
                    reason: reason,
                    activationId: activationId,
                    code: code,
                    detail: detail
                )
            }
        }
        let delay = firstFrameSafetyDelay
        Task { @MainActor [weak self, weak runtime] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, let runtime, !runtime.isFirstFrameShown, !runtime.isFailedStart,
                  self.isCurrentLaunch(activationId) else { return }
            print("[masko-agent] player: no first frame after \(Int(delay)) s for \(config.name)")
            runtime.showWithoutFirstFrame()
            self.startingShell.dismiss(activationId: activationId)
        }

        startingShell.runtimeWillCommit(activationId: activationId)
        surface.commit(
            MascotLaunchCommit(
                panelSet: launch.panelSet,
                observerPanel: launch.observerPanel,
                runtime: launch.runtime,
                physicsEngine: launch.physicsEngine
            )
        )
        didCommitRuntime(config)
        logPlayerLaunch("player_launch_committed", config: config, reason: reason, playable: nil)
    }

    /// The player refused this release (a canvas it cannot read). There is
    /// no second engine to fall back to: the refusal is recorded and the
    /// starting card closes. A mascot that was already on the panel keeps
    /// showing, because a new player that never showed a frame never
    /// replaces it on the stage.
    private func playerRefused(
        config: MaskoAnimationConfig,
        reason: String,
        activationId: UUID,
        code: String,
        detail: String?
    ) {
        guard isCurrentLaunch(activationId) else { return }
        var details = MaskoDeveloperTimeline.details([
            "reason": reason,
            "config_name": config.name,
            "refusal_code": code,
            "refusal_detail": detail ?? ""
        ])
        // The event keeps its old name and the analytics reason keeps its
        // `player_refused_` prefix, so the production refusal count is read
        // with the same queries as before the old engine was removed.
        details["name"] = .string("player_refused_fallback")
        MaskoDeveloperTimeline.shared.emit(
            .mascotOverlayLifecycleEvent,
            source: "mascot-launcher",
            level: .core,
            outcome: .failure,
            reason: code,
            details: details
        )
        AnalyticsService.shared.recordAnimationFailed(
            reason: "player_refused_\(code)",
            label: config.name
        )
        startingShell.dismiss(activationId: activationId)
    }

    private func logPlayerLaunch(
        _ name: String,
        config: MaskoAnimationConfig,
        reason: String,
        playable: MascotPlayableDelivery?
    ) {
        var fields = launchLogFields(config: config, reason: reason)
        fields["engine"] = "player"
        if let playable {
            fields["mascot_key"] = playable.mascotKey
            fields["release_id"] = playable.document.releaseId ?? "none"
            fields["wrapped_delivery"] = playable.document.isWrapped
        }
        var details = MaskoDeveloperTimeline.details(fields)
        details["name"] = .string(name)
        MaskoDeveloperTimeline.shared.emit(
            .mascotOverlayLifecycleEvent,
            source: "mascot-launcher",
            level: .detail,
            reason: reason,
            details: details
        )
    }

    /// Read at each launch: the control context is installed by the app
    /// shell, after this launcher may have been made.
    private func buildInputs(controlContext: OverlayControlContext) -> MascotPanelBuildInputs {
        MascotPanelBuildInputs(
            resizeState: resizeState,
            displayState: displayState,
            controlContext: controlContext,
            panelInstallCoordinator: panelInstallCoordinator,
            hudLayout: hudLayout,
            panelInteractionCoordinator: panelInteractionCoordinator,
            permissionPanelLifecycleCoordinator: permissionPanelLifecycleCoordinator
        )
    }

    private func currentMascotSize(fallback sidePixels: Int) -> () -> CGFloat {
        { [weak self] in CGFloat(self?.surface?.sizePixels ?? sidePixels) }
    }

    private var applyPosition: (CGPoint) -> Void {
        { [weak self] position in self?.surface?.applyPosition(position) }
    }

    func cancel() {
        activeLaunchID = UUID()
        startingShell.dismiss()
    }

    private func startLaunch() -> UUID {
        let launchID = UUID()
        activeLaunchID = launchID
        return launchID
    }

    private func isCurrentLaunch(_ launchID: UUID) -> Bool {
        activeLaunchID == launchID
    }

    private func launchLogFields(
        config: MaskoAnimationConfig,
        reason: String
    ) -> [String: Any] {
        [
            "reason": reason,
            "config_name": config.name,
            "initial_node": config.initialNode,
            "node_count": config.nodes.count,
            "edge_count": config.edges.count,
        ]
    }
}
