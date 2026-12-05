import AppKit
import Foundation

@Observable
@MainActor
final class AppStore {
    // MARK: - Data stores

    /// Store-backed compatibility shell for notification persistence and
    /// live runtime state while Control surfaces own caller-facing actions.
    /// See `Sources/Stores/NotificationStore.swift`.
    let notificationStore = NotificationStore()

    let sessionStore = SessionStore()
    let mascotStore = MascotStore()
    let hotkeyManager = GlobalHotkeyManager()
    let sessionSwitcherStore = SessionSwitcherStore()
    /// Radial app menu (⌥⌥) state. Mounted in the mascot-centered overlay and
    /// driven by the hotkey/router wiring below.
    let appMenuStore = AppMenuStore()
    let ideExtensionStatusStore = IDEExtensionStatusStore()
    /// The agents Masko connects, shared by the menu bar's "Connect agents"
    /// and the dial's Connect level so both always show the same states.
    let agentConnections: AgentConnectionsStore
    let appHealthSnapshotStore = AppHealthSnapshotStore(
        probes: SystemAppHealthProbes.codingAppProbes()
    )
    /// Retained mascot-anchored presentations. The surface arbiter selects which
    /// one the shared host renders; `appMenuStore` keeps menu item state.
    let overlayStore = MascotOverlayStore()
    let surfaceDecisionStore = MaskoSurfaceDecisionStore()
    let surfaceRehostingStore = MaskoSurfaceRehostingStore()
    /// Physical renderer for the space archetype. The shared arbiter owns
    /// which retained space is visible.
    let tokenLedger = TokenLedger()

    // MARK: - Event routing

    /// Shared HTTP listener owned by AppStore, with agent hooks, Hermes,
    /// OpenCode, debug, and dev-install routes riding on it.
    let localServer = LocalServer()

    /// The main event bus. Owns app-published event ingress and exposes
    /// Control ports for runtime callers.
    private(set) var bus: EventBus!

    /// Manages the lifecycle of all registered ``MaskoSystemApp`` instances.
    private var control: NotificationControlComposition!
    private var runtimeManager: AppRuntimeManager!
    /// The native app-surface presenter. Held so AppStore can mirror the
    /// Escape-eligible surface count into the hotkey manager's Esc gate. The exit
    /// request itself routes through AppRuntimeManager's lifecycle owner.
    private var sessionReconciler: AgentSessionReconciler!
    private var connectorRetryObserver: NSObjectProtocol?
    private var hotkeySyncCoordinator: AppStoreHotkeySyncCoordinator!
    private var surfaceCommandRouter: MaskoSurfaceCommandRouter?
    private var installRouteCoordinator: AppStoreInstallRouteCoordinator!
    private var environmentInputCoordinator: AppStoreEnvironmentInputCoordinator!
    private var interactionAnalyticsCoordinator: AppStoreInteractionAnalyticsCoordinator!

    /// The overlay, set by the app shell when it connects the overlay. The
    /// quick actions snooze, resize and change the mascot through it.
    @ObservationIgnored weak var overlayManager: OverlayManager?
    /// The first-launch tour while it plays. Observed, so the menu bar
    /// offers Skip while it runs and Replay after.
    var firstLaunchTour: FirstLaunchTour?
    /// The mascot's talk about the latest update, while it plays.
    var whatsNewTalk: WhatsNewTalk?

    // System app instances — registered in init, started in start().
    private var maskoCoreApp: MaskoCoreSystemApp!

    // Hook-driven connectors, owned by AppStore and registered in the
    // ConnectorRegistry.
    // Lifecycle:
    //   - Instances created in `init()` so they exist when AppRuntimeContext
    //     is built and apps subscribe.
    //   - Connectors are registered before `runtimeManager.start(bus:)`, so
    //     subscribers attach before connector lifecycle starts.
    //   - `connector.start()` is called after `runtimeManager.start(bus:)`,
    //     so events fire only when at least one app has subscribed.
    private var claudeCodeSource: ClaudeCodeSource!
    private var codexSource: CodexSource!
    private var kimiCodeSource: KimiCodeSource!
    private var grokBuildSource: GrokBuildSource!
    private var openCodeSource: OpenCodeSource!
    private var cursorSource: CursorSource!
    private var hermesSource: HermesSource!

    /// Local environment observers: idle, battery, network, time of
    /// day, interaction, etc. Single registry for raw mascot inputs.
    /// See `documentation/masko-desktop/mascot-state-inputs.md`.
    let environmentMonitor = EnvironmentMonitor()

    private var hookRouter: LocalHookRouter!

    /// Registry of first-class ``Connector`` instances. Apps subscribe by id;
    /// ``LocalHookRouter`` dispatches inbound hook payloads via this registry
    /// rather than holding hardcoded references to specific system apps.
    private(set) var connectorRegistry: ConnectorRegistry = ConnectorRegistry()

    private(set) var isReady = false
    private(set) var isRunning = false

    /// True once the launch sequence has resolved which mascot is active
    /// (account storage prepared, library synced, identity reconciled).
    /// Views use this to show a calm skeleton instead of flashing the
    /// "no active mascot" empty state during startup.
    private(set) var startupMascotResolved = false

    func markStartupMascotResolved() {
        startupMascotResolved = true
    }

    /// The mascot picked with Use before startup resolved the desk mascot.
    /// The overlay runtime does not exist yet, so startup shows it.
    @ObservationIgnored var mascotPickedDuringStartup: UUID?
    /// True while Ko is being fetched for a Mac with no mascot.
    @ObservationIgnored var isInstallingDefaultMascot = false
    private let lifecycleCoordinator = AppStoreLifecycleCoordinator()
    /// The local Masko MCP behind `POST /mcp`, built in init.
    @ObservationIgnored private var mcpRouter: MaskoMCPRouter?
    /// Heartbeat and relay for agents that run elsewhere (a Hermes on a server).
    @ObservationIgnored let relayClient = AgentRelayClient()
    /// Offers to take the person to a session that waits for their approval.
    @ObservationIgnored private var approvalGuide: ApprovalGuide?

    /// Last error from `HookInstaller.syncLaunchHooks()` at app start, or
    /// nil if the most recent attempt succeeded. Surfaced in the
    /// Connection Doctor's debug report so silent install failures (e.g.
    /// missing bundled hook-sender binary) stop being invisible.
    private(set) var lastHookInstallError: String?

    /// Installed by the app shell once ``OverlayManager`` exists.
    /// Keeps mascot execution behind a Control-layer boundary.
    weak var mascotOverlayRuntimeSurface: (any MascotOverlayRuntimeSurface)?

    /// Installed by the app shell once ``OverlayManager`` exists.
    /// Keeps app-originated placement behind the physics-backed overlay path.
    weak var mascotOverlayPlacementSurface: (any MascotOverlayPlacementSurface)?

    /// Installed by the app shell once ``OverlayManager`` exists.
    /// Keeps panel presentation actions behind a Control-facing surface.
    weak var overlayPresentationSurface: (any OverlayPresentationSurface)?

    /// One renderer-neutral owner of cross-renderer arbitration. AppStore does
    /// not own individual surface callbacks, identities, or visibility policy.
    @ObservationIgnored lazy var surfaceCoordinator = MaskoSurfaceCoordinator(
        decisionStore: surfaceDecisionStore
    )

    func surfaceParticipantsDidChange(reason: String = "surface_participants_changed") {
        surfaceCoordinator.scheduleReconciliation(reason: reason)
    }

    private static let activeMascotIdKey = "activeMascotId"

    private static func activeMascotIdKey(for userId: String) -> String {
        "\(activeMascotIdKey).\(userId)"
    }

    /// Saved mascot currently driving the persistent overlay. The overlay
    /// itself stores a config blob; this id lets marketplace updates replace
    /// that blob with the latest library version.
    var activeMascotId: UUID? = nil {
        didSet {
            SpeechBubbleStyleStore.shared.activeMascotId = activeMascotId?.uuidString
            guard let userId = accountDatabaseUserId ?? LocalStorage.currentUserId else {
                if let activeMascotId {
                    UserDefaults.app.set(activeMascotId.uuidString, forKey: Self.activeMascotIdKey)
                } else {
                    UserDefaults.app.removeObject(forKey: Self.activeMascotIdKey)
                }
                return
            }
            let key = Self.activeMascotIdKey(for: userId)
            if let activeMascotId {
                UserDefaults.app.set(activeMascotId.uuidString, forKey: key)
            } else {
                UserDefaults.app.removeObject(forKey: key)
            }
        }
    }

    var controlInteractionSurface: ControlInteractionSurface {
        control.interactionSurface
    }

    var controlSessionSurface: ControlSessionSurface {
        control.sessionSurface
    }

    var agentStatsChannel: AgentStatsDisplayChannel {
        control.agentStatsChannel
    }

    var mascotSpeechSurface: MascotSpeechSurface {
        control.mascotSpeechSurface
    }

    /// All registered system apps.
    var allSystemApps: [any MaskoSystemApp] {
        runtimeManager?.registeredSystemApps ?? []
    }

    func setActiveMascotId(_ id: UUID?) {
        let previous = activeMascotId
        if previous != id {
            print(
                "[masko-agent] Active mascot changed: previous=\(activeMascotLogSummary(for: previous)) current=\(activeMascotLogSummary(for: id))"
            )
        }
        activeMascotId = id
        updateAnalyticsSelectedMascot(for: id)
    }

    func activeMascotLogSummary(for id: UUID?) -> String {
        guard let id else { return "nil" }
        return Self.activeMascotLogSummary(
            mascotStore.mascots.first(where: { $0.id == id }),
            fallbackId: id
        )
    }

    static func activeMascotLogSummary(_ mascot: SavedMascot?, fallbackId: UUID? = nil) -> String {
        guard let mascot else {
            if let fallbackId { return "{id=\(fallbackId.uuidString), missing=true}" }
            return "nil"
        }

        let fields = [
            "id=\(mascot.id.uuidString)",
            "name=\(logValue(mascot.name))",
            "listing_id=\(logValue(mascot.listingId))",
            "slug=\(logValue(mascot.templateSlug))",
            "origin=\(mascot.origin)"
        ].joined(separator: ", ")
        return "{\(fields)}"
    }

    private static func logValue(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "nil" }
        return "\"\(value.replacingOccurrences(of: "\"", with: "\\\""))\""
    }

    /// The committed mascot as apps see it.
    static func mascotRuntimeSnapshot(for mascot: SavedMascot) -> MascotRuntimeSnapshot {
        let inputNames = MascotCanvasInput.names(in: mascot.config).sorted()
        let appBehaviorNames = Set(MaskoRuntimeLimits.behaviorFamilies)
        let behaviors = inputNames
            .filter { $0.hasPrefix(MascotCanvasInput.Behavior.prefix) }
            .compactMap { MascotBehaviorFamily(behaviorInputName: $0)?.rawValue }
            .filter(appBehaviorNames.contains)
        let actions = inputNames
            .filter { $0.hasPrefix(MascotCanvasInput.Action.prefix) }
            .map(MascotCanvasInput.Action.rawName(from:))
            .filter { !$0.isEmpty }
        return MascotRuntimeSnapshot(
            id: mascot.id.uuidString,
            mascotId: mascot.isOwnerMascot ? mascot.resourceId : nil,
            name: mascot.name,
            origin: mascot.origin,
            listingId: mascot.listingId,
            slug: mascot.templateSlug,
            graphVersion: mascot.config.version,
            initialNode: mascot.config.initialNode,
            inputNames: inputNames,
            behaviors: behaviors,
            actions: actions
        )
    }

    private func updateAnalyticsSelectedMascot(for id: UUID?) {
        guard let id else {
            AnalyticsService.shared.setSelectedMascot(nil)
            return
        }
        guard let mascot = mascotStore.mascots.first(where: { $0.id == id }) else {
            AnalyticsService.shared.setSelectedMascot(nil)
            return
        }
        AnalyticsService.shared.setSelectedMascot(analyticsIdentity(for: mascot))
    }

    private func analyticsIdentity(for mascot: SavedMascot) -> MascotAnalyticsIdentity {
        MascotAnalyticsIdentity(
            name: mascot.name,
            id: mascot.id,
            listingId: mascot.listingId
        )
    }

    func persistentMascotAnalyticsIdentity(
        for config: MaskoAnimationConfig
    ) -> MascotAnalyticsIdentity? {
        guard let activeMascotId,
              let mascot = mascotStore.mascots.first(where: { $0.id == activeMascotId }),
              mascot.config.name == config.name else {
            return nil
        }
        return analyticsIdentity(for: mascot)
    }

    func persistentMascotRuntimeDidCommit(_ config: MaskoAnimationConfig) {
        guard let activeMascotId else { return }
        let mascot = mascotStore.mascots.first { candidate in
            candidate.id == activeMascotId
                && candidate.config.name == config.name
                && candidate.config.version == config.version
                && candidate.config.initialNode == config.initialNode
        }
        guard let mascot else { return }
        runtimeManager.mascotRuntimeDidCommit(Self.mascotRuntimeSnapshot(for: mascot))
    }

    /// The desk mascot's player finished the reactions these one-off
    /// requests asked for (celebrate, a reminder answer, a cheer).
    func mascotReactionsFinished(requestIds: Set<String>) {
        runtimeManager?.mascotReactionsFinished(requestIds: requestIds)
    }

    func syncActiveMascotIdentity(fromVisibleConfig config: MaskoAnimationConfig?) {
        updateAnalyticsSelectedMascot(for: activeMascotId)
        guard let config else {
            AnalyticsService.shared.setVisibleMascot(nil)
            return
        }

        if let identity = persistentMascotAnalyticsIdentity(for: config) {
            AnalyticsService.shared.setVisibleMascot(identity)
            return
        }

        AnalyticsService.shared.setVisibleMascot(
            MascotAnalyticsIdentity(name: config.name)
        )
    }

    func refreshMascotUpdates(overlayManager: OverlayManager) async {
        // Public releases need no account, so they are checked signed out too.
        let publicUpdates = await mascotStore.checkPublicReleaseUpdates()
        applyPublicReleaseMascotUpdates(publicUpdates, overlayManager: overlayManager)

        guard let authContext = AuthService.shared.beginProtectedDesktopOperation()
        else { return }
        defer { AuthService.shared.endProtectedDesktopOperation() }

        let purchaseUpdates = await mascotStore.syncMarketplacePurchases()
        let marketplaceUpdates = await mascotStore.checkMarketplaceUpdates()
        let ownerUpdates = await mascotStore.checkOwnerMascotUpdates()
        guard AuthService.shared.isCurrent(authContext) else { return }
        syncActiveMascotIdentity(fromVisibleConfig: overlayManager.currentConfig)
        applyMarketplaceMascotUpdates(purchaseUpdates + marketplaceUpdates, overlayManager: overlayManager)
        applyOwnerMascotUpdates(ownerUpdates, overlayManager: overlayManager)
        reconcileActiveMascotAfterLibrarySync(
            overlayManager: overlayManager,
            activateIfNeeded: true
        )
    }

    func applyOwnerMascotUpdates(
        _ updates: [OwnerMascotUpdate],
        overlayManager: OverlayManager
    ) {
        guard !updates.isEmpty else { return }
        let activeUpdate = activeMascotId.flatMap { activeMascotId in
            updates.last(where: { $0.mascotId == activeMascotId })
        }
        guard let update = activeUpdate,
              overlayManager.isOverlayEnabled else { return }
        if overlayManager.isOverlayActive {
            overlayManager.showOverlayWithConfig(
                update.config,
                reason: "owner_mascot_update"
            )
        } else {
            overlayManager.updatePersistentOverlayConfig(update.config)
        }
    }

    /// After a removal that did not choose the next mascot itself: the
    /// active id never names a mascot that left the library (invariant I36).
    func reconcileActiveMascotIfRemoved() {
        guard let activeMascotId,
              !mascotStore.mascots.contains(where: { $0.id == activeMascotId && $0.isAllowedLibraryMascot }) else {
            return
        }
        if let overlayManager {
            reconcileActiveMascotAfterLibrarySync(overlayManager: overlayManager, activateIfNeeded: true)
        } else {
            setActiveMascotId(nil)
        }
    }

    @discardableResult
    func reconcileActiveMascotAfterLibrarySync(
        overlayManager: OverlayManager,
        activateIfNeeded: Bool
    ) -> SavedMascot? {
        let mascot: SavedMascot?
        if let activeMascotId,
           let activeMascot = mascotStore.mascots.first(where: { $0.id == activeMascotId && $0.isAllowedLibraryMascot }) {
            mascot = activeMascot
        } else {
            mascot = preferredAllowedMascotForActivation()
        }

        guard let mascot else {
            if activeMascotId != nil {
                setActiveMascotId(nil)
            }
            overlayManager.clearPersistentMascotRestoreState()
            syncActiveMascotIdentity(fromVisibleConfig: nil)
            return nil
        }

        if activeMascotId != mascot.id {
            setActiveMascotId(mascot.id)
        }
        assert(
            activeMascotId.map { id in mascotStore.mascots.contains { $0.id == id && $0.isAllowedLibraryMascot } } ?? true,
            "activeMascotId must name an allowed library mascot after a reconcile"
        )
        guard activateIfNeeded, overlayManager.isOverlayEnabled else {
            if !overlayManager.isOverlayActive {
                overlayManager.replacePersistentMascotRestoreConfig(mascot.config)
            }
            return mascot
        }

        if overlayManager.isOverlayActive {
            overlayManager.showOverlayWithConfig(
                mascot.config,
                reason: "library_reconcile"
            )
        } else {
            overlayManager.updatePersistentOverlayConfig(mascot.config)
            overlayManager.restoreIfNeeded()
        }
        syncActiveMascotIdentity(fromVisibleConfig: overlayManager.currentConfig)
        return mascot
    }

    private func preferredAllowedMascotForActivation() -> SavedMascot? {
        if let ko = mascotStore.mascots.first(where: {
            $0.isAllowedLibraryMascot &&
                KoMascotIdentity.matches(
                    listingId: $0.listingId,
                    slug: $0.templateSlug,
                    visibleName: $0.config.name,
                    publicCanvasId: $0.publicCanvasId
                )
        }) {
            return ko
        }
        return mascotStore.mascots.first(where: { $0.isAllowedLibraryMascot })
    }

    /// Shows the new release of the active public-link mascot. Only its
    /// config changes: the saved mascot keeps its id, so the active mascot
    /// stays the same, and an inactive one simply has the new release ready.
    func applyPublicReleaseMascotUpdates(
        _ updates: [PublicReleaseMascotUpdate],
        overlayManager: OverlayManager
    ) {
        guard let activeMascotId,
              let update = updates.last(where: { $0.mascotId == activeMascotId }),
              overlayManager.isOverlayEnabled else { return }
        guard overlayManager.isOverlayActive else {
            overlayManager.updatePersistentOverlayConfig(update.config)
            return
        }
        overlayManager.showOverlayWithConfig(update.config, reason: "public_release_update")
    }

    func applyMarketplaceMascotUpdates(
        _ updates: [MarketplaceMascotUpdate],
        overlayManager: OverlayManager
    ) {
        let update: MarketplaceMascotUpdate?
        if let activeMascotId {
            update = updates.last(where: { $0.mascotId == activeMascotId })
        } else if let currentName = overlayManager.currentConfig?.name {
            update = updates.last(where: { $0.name == currentName || $0.config.name == currentName })
        } else {
            update = nil
        }

        guard let update else {
            return
        }
        setActiveMascotId(update.mascotId)

        guard overlayManager.isOverlayEnabled else {
            return
        }
        guard overlayManager.isOverlayActive else {
            overlayManager.updatePersistentOverlayConfig(update.config)
            return
        }
        overlayManager.showOverlayWithConfig(update.config, reason: "marketplace_update")
    }

    var controlFocusSurface: ControlFocusSurface {
        control.focusSurface(
            sessionListOpenHandler: { [weak self] in self?.openAgentsList() }
        )
    }


    /// True while local data moves into an account's storage, so an account
    /// switch cannot rebind the databases halfway through a move.
    private var isMigratingAccountStorage = false
    private var accountDatabase = AppDatabase.shared
    private var accountDatabaseUserId = LocalStorage.currentUserId
    private var accountStoragePreparationTask: Task<Bool, Never>?
    private var accountStoragePreparationUserId: String?

    @discardableResult
    func prepareAccountStorageAfterSignIn(userId: String) async -> Bool {
        if accountStoragePreparationUserId == userId,
           let accountStoragePreparationTask {
            return await accountStoragePreparationTask.value
        }
        guard accountStoragePreparationTask == nil else { return false }

        accountStoragePreparationUserId = userId
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            defer {
                self.accountStoragePreparationTask = nil
                self.accountStoragePreparationUserId = nil
            }
            return await self.performAccountStoragePreparation(userId: userId)
        }
        accountStoragePreparationTask = task
        return await task.value
    }

    private func performAccountStoragePreparation(userId: String) async -> Bool {
        isMigratingAccountStorage = true
        let accountChanged = accountDatabaseUserId != userId
        let currentDatabase = accountDatabase
        let currentDatabaseUserId = accountDatabaseUserId
        let preparation: (
            database: AppDatabase,
            transfer: AppDatabase.AnonymousAccountTransferResult
        )
        do {
            preparation = try await Task.detached(priority: .utility) {
                let userDatabase = accountChanged
                    ? AppDatabase(userId: userId)
                    : currentDatabase
                let anonymousDatabase = currentDatabaseUserId == nil
                    ? currentDatabase
                    : AppDatabase(userId: nil)
                let transfer = try userDatabase.transferAnonymousAccountRows(
                    from: anonymousDatabase
                )
                return (userDatabase, transfer)
            }.value
        } catch {
            print("[masko-agent] could not migrate local account data: \(error.localizedDescription)")
            isMigratingAccountStorage = false
            return false
        }

        accountDatabase = preparation.database
        accountDatabaseUserId = userId
        if accountChanged || preparation.transfer == .transferred {
            notificationStore.rebind(database: accountDatabase)
            tokenLedger.rebind(database: accountDatabase)
        }
        if accountChanged {
            mascotStore.reloadFromStorage(userId: userId)
            sessionStore.reloadFromStorage(userId: userId)
        }
        reloadActiveMascotId(for: userId)
        isMigratingAccountStorage = false
        return accountChanged
    }

    @discardableResult
    func rebindAccountStorageForAccountSwitch(
        previousUserId: String?,
        newUserId: String
    ) -> Bool {
        guard !isMigratingAccountStorage else { return false }
        if let previousUserId, !previousUserId.isEmpty {
            reconcileOrphanedPendingNotifications(userId: previousUserId)
        }

        isMigratingAccountStorage = true
        let userDatabase = AppDatabase(userId: newUserId)
        accountDatabase = userDatabase
        accountDatabaseUserId = newUserId
        notificationStore.rebind(database: accountDatabase)
        tokenLedger.rebind(database: accountDatabase)
        mascotStore.reloadFromStorage(userId: newUserId)
        sessionStore.reloadFromStorage(userId: newUserId)
        reloadActiveMascotId(for: newUserId)
        isMigratingAccountStorage = false
        restartRuntimeForAccountChange()
        return true
    }

    /// Reload the signed-in account's local library and pull marketplace
    /// purchases from masko.ai so the mascots on this Mac match the account.
    func syncAccountLibraryAfterSignIn(overlayManager: OverlayManager) async {
        guard let authContext = AuthService.shared.beginProtectedDesktopOperation()
        else { return }
        defer { AuthService.shared.endProtectedDesktopOperation() }
        guard let userId = accountDatabaseUserId ?? LocalStorage.currentUserId,
              userId == authContext.userId else { return }

        reloadActiveMascotId(for: userId)
        let updates = await mascotStore.syncMarketplacePurchases()
        guard AuthService.shared.isCurrent(authContext) else { return }
        applyMarketplaceMascotUpdates(updates, overlayManager: overlayManager)
        reconcileActiveMascotAfterLibrarySync(
            overlayManager: overlayManager,
            activateIfNeeded: true
        )
    }

    func reloadActiveMascotId(for userId: String) {
        activeMascotId = Self.loadStoredActiveMascotId(for: userId)
        updateAnalyticsSelectedMascot(for: activeMascotId)
    }

    func reconcileVisibleMascotAfterAccountChange(overlayManager: OverlayManager) async {
        overlayManager.resetMascotStateForAccountChange()
        await syncAccountLibraryAfterSignIn(overlayManager: overlayManager)
        guard accountDatabaseUserId ?? LocalStorage.currentUserId != nil else {
            activeMascotId = nil
            updateAnalyticsSelectedMascot(for: nil)
            return
        }
        overlayManager.restoreIfNeeded()
        syncActiveMascotIdentity(fromVisibleConfig: overlayManager.currentConfig)
        // An account with no mascot yet starts with Ko, like a first launch.
        await installDefaultMascotIfNeeded(overlayManager: overlayManager)
    }

    private static func loadStoredActiveMascotId(for userId: String) -> UUID? {
        let scopedKey = activeMascotIdKey(for: userId)
        if let raw = UserDefaults.app.string(forKey: scopedKey),
           let id = UUID(uuidString: raw) {
            return id
        }
        if let raw = UserDefaults.app.string(forKey: activeMascotIdKey),
           let id = UUID(uuidString: raw) {
            UserDefaults.app.set(raw, forKey: scopedKey)
            UserDefaults.app.removeObject(forKey: activeMascotIdKey)
            return id
        }
        return nil
    }

    /// Signed out (or the stored session was rejected at launch): local
    /// data moves back to the anonymous storage. The agents keep running.
    func resetAccountStorageAfterSignOut(previousUserId: String?) {
        if let previousUserId, !previousUserId.isEmpty {
            reconcileOrphanedPendingNotifications(userId: previousUserId)
        }

        accountDatabase = AppDatabase(userId: nil)
        accountDatabaseUserId = nil
        notificationStore.rebind(database: accountDatabase)
        tokenLedger.rebind(database: accountDatabase)
        mascotStore.clearInMemoryLibrary()
        sessionStore.clearInMemorySessions()
        activeMascotId = nil
        updateAnalyticsSelectedMascot(for: nil)
        AnalyticsService.shared.setVisibleMascot(nil)
        isMigratingAccountStorage = false
        restartRuntimeForAccountChange()
    }

    private func reconcileOrphanedPendingNotifications(userId: String) {
        let database = AppDatabase(userId: userId)
        do {
            try NotificationRepository(db: database.dbQueue).reconcileOrphanedPending()
        } catch {
            print("[masko-agent] Failed to reconcile stale pending notifications for signed-out user: \(error)")
        }
    }

    /// The quick actions: Agents, Connect, Change mascot, Snooze and Size.
    func buildAppMenuItems() -> [AppMenuItem] {
        // A talk the person has not heard sits on the first ring.
        [.sessions, .connectMenu, .changeMascot, .snoozeMenu, .settingsMenu]
            + (hasUnheardWhatsNew ? [.whatsNew] : [])
    }

    /// The mascots Change mascot offers: the one on the desk first, then
    /// the most recently installed or updated. Only mascots on this Mac,
    /// so it works offline and signed out.
    func mascotPickerItems() -> [AppMenuItem] {
        let mascots = mascotStore.mascots
            .filter(\.isAllowedLibraryMascot)
            .sorted { lhs, rhs in
                if (lhs.id == activeMascotId) != (rhs.id == activeMascotId) {
                    return lhs.id == activeMascotId
                }
                return (lhs.versionInstalledAt ?? lhs.addedAt) > (rhs.versionInstalledAt ?? rhs.addedAt)
            }
        return mascots.map { mascot in
            AppMenuItem.mascot(
                id: mascot.id,
                name: mascot.name,
                thumbnailURL: MascotThumbnail.url(for: mascot.config),
                isActive: mascot.id == activeMascotId
            )
        }
    }

    /// Build the `GET /v1/debug/sessions` snapshot from current store state.
    private func buildSessionsSnapshot() -> SessionsSnapshotResponse {
        let now = Date()
        let rows = sessionStore.sessions.map { session in
            SessionSnapshot(
                sessionId: session.id,
                source: session.agentSource.rawValue,
                phase: session.phase.rawValue,
                status: session.status.rawValue,
                projectName: session.projectName,
                activeSubagentCount: session.activeSubagentCount,
                lastEventAgeSeconds: session.lastEventAt.map { now.timeIntervalSince($0) },
                sessionTokens: tokenLedger.tokensForSession(session.id),
                lastToolName: session.lastToolName,
                lastToolInputs: session.lastToolName.map { name in
                    AgentToolReaction.candidates(forToolName: name)
                        .map(MascotCanvasInput.Action.inputName(for:))
                },
                title: session.title,
                hostSessionId: session.hostSessionId
            )
        }
        return SessionsSnapshotResponse(
            sessions: rows,
            lifetimeTokens: tokenLedger.lifetimeTokens,
            todayTokens: tokenLedger.todayTokens
        )
    }

    #if DEBUG
    private func buildDebugDesktopState() -> DebugDesktopStateResponse {
        let runningAppIds = Set(runtimeManager.runningApps.map(\.id))
        let apps = allSystemApps.map(\.id).sorted().map { appId in
            DebugDesktopAppState(
                appId: appId,
                running: runningAppIds.contains(appId)
            )
        }

        let statsState = agentStatsChannel.displayState
        let stats = DebugDesktopStatsState(
            isVisible: statsState.isVisible,
            sourceAppIds: statsState.sourceAppIds.sorted(),
            activeSessionCount: statsState.stats.activeSessionCount,
            runningSessionCount: statsState.stats.runningSessionCount,
            activeSubagentCount: statsState.stats.activeSubagentCount,
            compactCount: statsState.stats.compactCount,
            activeInteractionCount: statsState.stats.activeInteractionCount
        )

        let activeInteractions = control.interactionReader.activeInteractionDisplays.map { display in
            DebugDesktopInteractionState(
                id: display.id.uuidString,
                kind: "request",
                sourceId: display.notification.sourceId,
                sessionId: display.sessionId
            )
        }

        let winnerId = runtimeManager.resolvedMascotWinner?.id
        let mascotRequests = runtimeManager.activeMascotRequests.map { request in
            DebugDesktopMascotRequestState(
                id: request.id,
                source: request.source,
                appId: request.appId,
                input: request.name,
                isWinner: request.id == winnerId
            )
        }

        let health = appHealthSnapshotStore.snapshotsById.values.map { snapshot in
            DebugDesktopHealthState(
                appId: snapshot.appId,
                status: debugHealthStatus(snapshot.status),
                phase: snapshot.phase.logValue,
                reason: snapshot.reason?.rawValue
            )
        }

        let connectors = connectorRegistry.registeredConnectorIds.sorted().map { connectorId in
            DebugDesktopConnectorState(
                connectorId: connectorId,
                active: connectorRegistry.isActive(connectorId: connectorId),
                ownerCount: connectorRegistry.ownerCount(connectorId: connectorId)
            )
        }
        let hookProbeSources = [
            "claude-code",
            "codex-cli",
            "cursor",
            "kimi-code",
            "grok-build",
            "opencode",
            "hermes",
            "masko-verifier-unknown",
        ]
        let hookRoutes = Dictionary(uniqueKeysWithValues: hookProbeSources.map { source in
            let event = AgentEvent(hookEventName: "MaskoVerifierProbe", source: source)
            return (source, connectorRegistry.hookRoute(for: event).stateName)
        })
        let ideExtensions = ideExtensionStatusStore.statuses.map { status in
            DebugDesktopIDEState(
                command: status.command,
                state: status.state.name,
                failureKind: status.probeFailure?.kind.rawValue
            )
        }
        let runtime = DebugDesktopRuntimeState(
            localServerLifecycle: localServer.lifecycleState.rawValue,
            localServerPort: localServer.port,
            connectors: connectors,
            hookRoutes: hookRoutes,
            hookRoutingCounts: HookDiagnostics.shared.routingStatusCounts(),
            ideStatusRefreshCompleted: ideExtensionStatusStore.lastRefreshedAt != nil
                && !ideExtensionStatusStore.isRefreshing,
            ideExtensions: ideExtensions,
            ideProbeFailureCount: ideExtensions.filter { $0.failureKind != nil }.count
        )

        var response = DebugDesktopStateResponse(
            status: "ok",
            capturedAt: Date(),
            apps: apps,
            sessions: buildSessionsSnapshot().sessions,
            stats: stats,
            interactions: activeInteractions.sorted { $0.id < $1.id },
            mascotRequests: mascotRequests.sorted { $0.id < $1.id },
            health: health.sorted { $0.appId < $1.appId }
        )
        response.runtime = runtime
        return response
    }

    private func debugHealthStatus(_ status: SystemAppOverviewStatus) -> String {
        switch status {
        case .connected: return "connected"
        case .ready: return "ready"
        case .disconnected: return "disconnected"
        case .unavailable: return "unavailable"
        }
    }
    #endif

    /// True while the menu bar's "Repair connections" runs.
    private(set) var isRepairingConnections = false

    /// The menu bar's "Repair connections": the Connection Doctor's repair
    /// (server, port file, agent link, token file and every connected agent),
    /// then fresh agent states in the menu.
    func repairConnections() async {
        guard !isRepairingConnections else { return }
        isRepairingConnections = true
        let doctor = ConnectionDoctor(
            localServer: localServer,
            notifications: notificationStore,
            sessions: controlSessionSurface,
            mascotStore: mascotStore
        )
        await doctor.repairAll()
        if let error = doctor.repairError {
            AnalyticsService.shared.captureOperationalError(
                ConnectionRepairError(message: error),
                operation: "connection_repair"
            )
        }
        await agentConnections.repairFinished(error: doctor.repairError)
        appHealthSnapshotStore.refresh(
            appIds: AgentConnectionTarget.allCases.map(\.rawValue),
            reason: .installActionCompleted
        )
        isRepairingConnections = false
    }

    /// Connects or disconnects one agent, from the menu bar or the dial.
    @discardableResult
    func toggleAgentConnection(_ target: AgentConnectionTarget) async -> AgentConnectionOutcome {
        await agentConnections.toggle(target) { [weak self] target in
            self?.appHealthSnapshotStore.refresh(appIds: [target.rawValue], reason: .installActionCompleted)
        }
    }

    /// Quick actions > Connect > an agent: connects or disconnects it, then
    /// says what happened in a short toast next to the mascot.
    @discardableResult
    func toggleAgentConnectionFromDial(_ target: AgentConnectionTarget) async -> AgentConnectionOutcome {
        let outcome = await toggleAgentConnection(target)
        firstLaunchTour?.agentConnectionFinished(outcome)
        control.notificationChannel.showToast(
            title: outcome.toastTitle(for: target),
            body: outcome.toastBody,
            category: .system,
            sourceId: target.rawValue,
            duration: 3
        )
        return outcome
    }

    /// Installs or removes the terminal tab extension of one IDE from the
    /// menu bar.
    func toggleIDEExtension(_ status: ExtensionInstaller.IDEStatus) async {
        do {
            if status.isInstalled {
                try await ideExtensionStatusStore.uninstall(command: status.command)
            } else {
                try await ideExtensionStatusStore.install(command: status.command)
            }
            agentConnections.recordFailure(nil)
        } catch {
            agentConnections.recordFailure("\(status.name): \(error.localizedDescription)")
        }
    }

    private func runConnectionDoctorReport(
        reply: @escaping (ConnectionDoctorReportResponse) -> Void
    ) async {
        let doctor = ConnectionDoctor(
            localServer: localServer,
            notifications: notificationStore,
            sessions: controlSessionSurface,
            mascotStore: mascotStore
        )
        await doctor.runDiagnostics()
        if let code = await doctor.sendReport(launchInstallError: lastHookInstallError) {
            reply(ConnectionDoctorReportResponse(status: "sent", shortCode: code, error: nil))
        } else {
            reply(ConnectionDoctorReportResponse(
                status: "error",
                shortCode: nil,
                error: "report-upload-failed"
            ))
        }
    }

    /// True when a diagnostics entry is a real hook from the given agent.
    /// Internal for tests: wrong per-agent matching would make the Connection
    /// Doctor misreport (e.g. think Claude is silent while Codex hooks flow).
    static func diagnosticEntry(_ entry: HookDiagnostics.Entry, matches source: AgentSource) -> Bool {
        let hay = ((entry.assistantClientKind ?? "") + " " + (entry.source ?? "")).lowercased()
        switch source {
        case .claudeCode: return hay.contains("claude") && !hay.contains("cowork")
        case .codex: return hay.contains("codex")
        case .kimiCode: return hay.contains("kimi")
        case .grokBuild: return hay.contains("grok")
        case .openCode: return hay.contains("opencode") || hay.contains("open-code")
        case .hermes: return hay.contains("hermes")
        default: return false
        }
    }

    /// The runtime picks up the new account's mascot identity and sessions
    /// after a sign-in, a sign-out or an account switch.
    private func restartRuntimeForAccountChange() {
        guard isRunning else { return }
        try? runtimeManager.start(bus: bus)
        updateAnalyticsSelectedMascot(for: activeMascotId)
        sessionReconciler.start()
        connectorRegistry.retryInactiveDemandedConnectors()
    }

    init(agentConnectionInstallers: AgentConnectionInstallers = .live) {
        agentConnections = AgentConnectionsStore(installers: agentConnectionInstallers)
        // `notificationStore.init()` already opens the DB, runs the
        // schema migration, renames legacy JSON files to .bak-<date>, and
        // reconciles any orphaned pending rows. Nothing else to do here.

        let runtimeComponents = AppStoreRuntimeBootstrap.build(
            notificationStore: notificationStore,
            sessionStore: sessionStore,
            tokenLedger: tokenLedger,
            localServer: localServer,
            callbacks: AppStoreRuntimeCallbacks(
                mascotRuntimeSurface: { [weak self] in self?.mascotOverlayRuntimeSurface },
                mascotPlacementSurface: { [weak self] in self?.mascotOverlayPlacementSurface }
            )
        )
        self.bus = runtimeComponents.bus
        self.control = runtimeComponents.control
        self.runtimeManager = runtimeComponents.runtimeManager
        self.control.mascotSpeechSurface.onStateChanged = { [weak self] in
            self?.surfaceParticipantsDidChange()
        }
        self.sessionReconciler = runtimeComponents.sessionReconciler
        self.connectorRegistry = runtimeComponents.connectorRegistry
        self.hookRouter = runtimeComponents.hookRouter
        self.maskoCoreApp = runtimeComponents.maskoCoreApp
        self.claudeCodeSource = runtimeComponents.claudeCodeSource
        self.codexSource = runtimeComponents.codexSource
        self.kimiCodeSource = runtimeComponents.kimiCodeSource
        self.grokBuildSource = runtimeComponents.grokBuildSource
        self.openCodeSource = runtimeComponents.openCodeSource
        self.cursorSource = runtimeComponents.cursorSource
        self.hermesSource = runtimeComponents.hermesSource
        self.environmentInputCoordinator = AppStoreEnvironmentInputCoordinator(
            environmentMonitor: environmentMonitor,
            bus: bus,
            overlayRuntimeSurface: { [weak self] in self?.mascotOverlayRuntimeSurface }
        )
        self.installRouteCoordinator = AppStoreInstallRouteCoordinator(
            localServer: localServer,
            installDevMascot: { [mascotStore] request in
                let mascot = mascotStore.addOrUpdateFromDev(
                    config: request.config,
                    slug: request.slug
                )
                return mascot.id
            },
            removeDevMascots: { [weak self, mascotStore] request in
                let removed = mascotStore.removeDevMascots(slug: request.slug, name: request.name)
                self?.reconcileActiveMascotIfRemoved()
                return removed
            },
            useMascot: { [weak self] id in
                guard let self, let overlayManager = self.overlayManager else {
                    self?.setActiveMascotId(id)
                    return
                }
                self.useMascot(id, overlayManager: overlayManager, reason: "dev_install")
            }
        )
        self.interactionAnalyticsCoordinator = AppStoreInteractionAnalyticsCoordinator(
            interactionObserver: bus,
            resolutionObserver: controlInteractionSurface
        )

        installRouteCoordinator.install()
        localServer.onConnectionDoctorReportRequested = { [weak self] reply in
            Task { @MainActor in
                guard let self else {
                    reply(ConnectionDoctorReportResponse(
                        status: "error",
                        shortCode: nil,
                        error: "app-store-unavailable"
                    ))
                    return
                }
                await self.runConnectionDoctorReport(reply: reply)
            }
        }

        // GET /v1/debug/sessions - read-only live snapshot built from the
        // session store and token ledger (both main-actor state).
        localServer.onSessionsSnapshotRequested = { [weak self] reply in
            Task { @MainActor in
                guard let self else {
                    reply(SessionsSnapshotResponse(sessions: [], lifetimeTokens: 0, todayTokens: 0))
                    return
                }
                reply(self.buildSessionsSnapshot())
            }
        }
        interactionAnalyticsCoordinator.install()

        hotkeySyncCoordinator = AppStoreHotkeySyncCoordinator(
            hotkeyManager: hotkeyManager,
            sessionSwitcherStore: sessionSwitcherStore,
            sessionSurface: controlSessionSurface,
            interactionSurface: controlInteractionSurface,
            focusSurface: controlFocusSurface,
            sessionPhases: sessionStore,
            mascotRuntimeSurface: { [weak self] in self?.mascotOverlayRuntimeSurface },
            callbacks: AppStoreHotkeySyncCoordinator.OverlayCallbacks(
                showExpandedRequest: { [weak self] in
                    self?.overlayPresentationSurface?.showExpandedPermission()
                },
                showSessionSwitcher: { [weak self] in
                    self?.overlayPresentationSurface?.showSessionSwitcher()
                    self?.surfaceParticipantsDidChange()
                },
                updateSessionSwitcher: { [weak self] in
                    self?.overlayPresentationSurface?.updateSessionSwitcher()
                    self?.surfaceParticipantsDidChange()
                },
                dismissSessionSwitcher: { [weak self] in
                    self?.overlayPresentationSurface?.dismissSessionSwitcher()
                    self?.surfaceParticipantsDidChange()
                },
                isExpandedInteractionActive: { [weak self] in
                    self?.overlayPresentationSurface?.isExpandedInteractionActive ?? false
                },
                repositionForToast: { [weak self] in self?.overlayPresentationSurface?.repositionForToast() },
                surfaceParticipantsChanged: { [weak self] in self?.surfaceParticipantsDidChange() }
            )
        )
        hotkeySyncCoordinator.install()

        wireAppMenu()
        wireMaskoMCP()
    }

    /// `POST /mcp` runs the local Masko MCP tools against this store.
    private func wireMaskoMCP() {
        let host = MaskoMCPAppHost(store: self)
        let router = MaskoMCPRouter(toolbox: MaskoMCPToolbox(host: host))
        mcpRouter = router
        let guide = ApprovalGuide(store: self, host: host)
        approvalGuide = guide
        guide.start()
        relayClient.start()
        localServer.onMCPRequest = { [weak router] body, clientName in
            guard let router else {
                return .json(MaskoMCPRouter.error(id: nil, code: .invalidRequest, message: "Masko Agent is shutting down"))
            }
            return await router.handle(body, clientName: clientName)
        }
    }

    /// A canvas action an agent drives through the local MCP (walk, point,
    /// play), as the canvas names it: held as a request while true, above an
    /// agent's working pose and below a grab, and cleared when false.
    func publishAgentInput(_ name: String, value: Bool, speed: Double? = nil) {
        guard let context = runtimeManager?.localAgentMascotContext(source: MaskoMCPAppHost.interactionSource) else { return }
        // Keyed by input, so a new request for the same input replaces the last.
        let key = "agent-move:\(name)"
        context.clearBehavior(key: key)
        guard value else { return }
        let routing = MascotRoutingPolicy(delivery: .responsive, entry: .followPath)
        let payload = speed.map { MascotBehaviorPayload(motion: MascotBehaviorMotion(speed: $0)) }
        let family = MascotBehaviorFamily.allCases.first { $0.inputName == name }
        context.transaction { transaction in
            if let family {
                transaction.behavior(family, priority: Self.agentMovePriority, mode: .interrupt,
                                     routingPolicy: routing, payload: payload, key: key)
            } else {
                transaction.action(MascotCanvasInput.Action.rawName(from: name), priority: Self.agentMovePriority,
                                   mode: .interrupt, routingPolicy: routing, key: key, payload: payload)
            }
        }
    }

    /// A move an agent asked for (walk, point, play) finishes: above agent
    /// working poses (60), cards (85) and turn-complete celebrations (90),
    /// which otherwise cut a walk off after one pass; below an agent error (94).
    static let agentMovePriority = 92.0

    /// What choosing a quick actions item does. Items that open a level
    /// (mascots, snooze, size) push it; the others act and the dial closes
    /// before this runs.
    private func activateMenuItem(_ item: AppMenuItem) {
        print("[masko-agent] quick action: \(item.id)")
        switch item {
        case .sessions:
            openAgentsList()
        case .connectMenu:
            Task { await showConnectLevel(page: 0, replacingLevel: false) }
        case let .moreAgents(page):
            Task { await showConnectLevel(page: page, replacingLevel: true) }
        case let .agent(target, _):
            Task { await toggleAgentConnectionFromDial(target) }
        case .changeMascot:
            showMascotLevel(page: 0, replacingLevel: false)
        case let .moreMascots(page):
            showMascotLevel(page: page, replacingLevel: true)
        case let .mascot(id, _, _, _):
            guard let overlayManager else { return }
            useMascot(id, overlayManager: overlayManager, reason: "quick_actions")
        case .snoozeMenu:
            appMenuStore.push(items: AppMenuItem.snoozeLevel(), selectedIndex: 1)
        case let .snooze(minutes):
            overlayManager?.snooze(minutes: minutes)
        case .sizeMenu:
            let level = AppMenuItem.sizeLevel(
                currentPixels: overlayManager?.currentSizePixels ?? OverlaySize.medium.rawValue
            )
            appMenuStore.push(
                items: level,
                selectedIndex: level.firstIndex(where: \.isCurrent) ?? 1
            )
            overlayManager?.showMascotResizeHandle()
        case let .size(size, _):
            overlayManager?.stopMascotResizeMode()
            overlayManager?.currentSizePixels = size.rawValue
        case .settingsMenu:
            appMenuStore.push(
                items: AppMenuItem.settingsLevel(
                    isMuted: SoundPreference.shared.isMuted,
                    canReplayTour: canReplayFirstLaunchTour,
                    hasWhatsNew: canPlayWhatsNew
                ),
                selectedIndex: 1
            )
        case let .mute(isMuted):
            SoundPreference.shared.isMuted = !isMuted
            AnalyticsService.shared.track(.soundMuteChanged, properties: ["muted": !isMuted, "source": "dial"])
        case .hideMascot:
            if let overlayManager {
                hideMascotOverlay(overlayManager, source: "dial", showsWayBack: true)
            }
        case .replayTour:
            replayFirstLaunchTour()
        case .whatsNew:
            playWhatsNew()
        case .ownMascot:
            NSWorkspace.shared.open(FirstLaunchTour.ownMascotPage)
        case .quit:
            AppDelegate.quit(.menuBar)
        case .back:
            appMenuStore.pop()
        }
    }

    /// Wire the quick actions dial (⌥⌥ or a right-click on the mascot):
    /// route confirmed items, and rewire the double-tap / arrow / enter / esc
    /// hotkeys to the dial while it is active. Agents opens the session
    /// switcher next to the mascot.
    private func wireAppMenu() {
        appMenuStore.onConfirm = { [weak self] item in
            guard let self else { return }
            if !item.opensLevel {
                self.closeAppMenu()
            }
            self.activateMenuItem(item)
        }
        appMenuStore.onAutoDismiss = { [weak self] in
            self?.closeAppMenu()
        }
        appMenuStore.onOpenRequest = { [weak self] trigger in
            self?.openAppMenu(trigger: trigger)
        }

        // ⌥⌥ now opens the app menu instead of the session switcher. We override
        // the hotkey callback AFTER hotkeySyncCoordinator.install() so this wins.
        hotkeyManager.onAppMenuOpen = { [weak self] in
            self?.openAppMenu(trigger: .doubleTap)
        }
        let menuCommandHandler = MaskoAppMenuSurfaceCommandHandler(
            store: appMenuStore,
            activate: { [weak self] item in
                self?.activateMenuItem(item)
            },
            close: { [weak self] in
                self?.closeAppMenu()
            }
        )
        let surfaceCommandRegistry = MaskoSurfaceCommandRegistry()
        surfaceCommandRegistry.register(menuCommandHandler.surfaceCommandRegistration)
        surfaceCommandRegistry.register(hotkeySyncCoordinator.surfaceCommandRegistrations)
        self.surfaceCommandRouter = MaskoSurfaceCommandRouter(
            hotkeyManager: hotkeyManager,
            registry: surfaceCommandRegistry
        )
        #if DEBUG
        localServer.onDebugDesktopStateRequested = { [weak self] in
            self?.buildDebugDesktopState() ?? DebugDesktopStateResponse(
                status: "unavailable",
                capturedAt: Date(),
                apps: [],
                sessions: [],
                stats: DebugDesktopStatsState(
                    isVisible: false,
                    sourceAppIds: [],
                    activeSessionCount: 0,
                    runningSessionCount: 0,
                    activeSubagentCount: 0,
                    compactCount: 0,
                    activeInteractionCount: 0
                ),
                interactions: [],
                mascotRequests: [],
                health: []
            )
        }
        localServer.onDebugSurfaceCommandRequested = { [weak self] command in
            self?.surfaceCommandRouter?.route(command) ?? false
        }
        localServer.onDebugInteractionResponseRequested = { [weak self] request in
            guard let self,
                  let interactionId = request.interactionId
                    ?? self.controlInteractionSurface.topVisibleRequestCard?.id else {
                return false
            }
            switch request.action {
            case .allow:
                self.controlInteractionSurface.decide(interactionId: interactionId, .allow)
            case .deny:
                self.controlInteractionSurface.decide(interactionId: interactionId, .deny)
            case .answers:
                guard let answers = request.answers else { return false }
                self.controlInteractionSurface.submitAnswers(
                    interactionId: interactionId,
                    answers
                )
            case .feedback:
                guard let feedback = request.feedback else { return false }
                self.controlInteractionSurface.submitFeedback(
                    interactionId: interactionId,
                    feedback
                )
            }
            return true
        }
        localServer.onDebugRawInputRequested = { [weak self] name, value in
            self?.bus.publish(MascotInput(
                stage: .raw,
                name: name,
                value: value,
                source: "developer"
            ))
        }
        #endif
        hotkeyManager.onSurfaceCommand = { [weak self] command in
            self?.surfaceCommandRouter?.route(command)
        }
        hotkeyManager.onFocusedSurfaceCommand = { [weak self] command, surfaceID in
            self?.surfaceCommandRouter?.route(command, toFocusedSurface: surfaceID) ?? false
        }
        surfaceDecisionStore.onDecisionsChanged = { [weak self] decisions in
            self?.surfaceCommandRouter?.applySurfaceDecisions(decisions)
        }
    }

    /// Agents: the agents running on this Mac, next to the mascot. The same
    /// list the stats pill opens when several agents run.
    func openAgentsList() {
        hotkeyManager.onSessionSwitcherOpen?()
    }

    /// Connect: every agent with its state, as a level of the open dial.
    /// The states are read fresh first (a few small files), so the chips
    /// match what the menu bar would show. Nothing happens when the person
    /// closed the dial or moved to another level meanwhile.
    func showConnectLevel(page: Int, replacingLevel: Bool) async {
        let levelBefore = appMenuStore.items
        await agentConnections.refreshNow()
        guard appMenuStore.isActive, appMenuStore.items == levelBefore else { return }
        let level = AppMenuItem.connectLevel(states: agentConnections.states, page: page)
        // Back is first; the first agent is selected.
        if replacingLevel {
            appMenuStore.replaceLevel(items: level, selectedIndex: 1)
        } else {
            appMenuStore.push(items: level, selectedIndex: 1)
        }
    }

    /// Change mascot: the mascots on this Mac as a level of the open dial,
    /// the one on the desk selected first.
    private func showMascotLevel(page: Int, replacingLevel: Bool) {
        let mascots = mascotPickerItems()
        guard !mascots.isEmpty else { return }
        let level = AppMenuItem.mascotLevel(mascots, page: page)
        // Back is first; the first mascot of the page is selected.
        if replacingLevel {
            appMenuStore.replaceLevel(items: level, selectedIndex: 1)
        } else {
            appMenuStore.push(items: level, selectedIndex: 1)
        }
    }

    func openAppMenu(trigger: AppMenuOpenTrigger) {
        // Snapshot how many toasts/cards are about to be hidden behind the menu
        // so the menu can show a small "N waiting" badge.
        let surface = control.interactionSurface
        let waiting = surface.orderedToasts.count
            + surface.activeRequestCards.count
        appMenuStore.open(
            items: buildAppMenuItems(),
            waiting: waiting,
            trigger: trigger
        )
        // Read once per opening: the talk can only be heard with the dial closed.
        appMenuStore.attentionItemID = hasUnheardWhatsNew ? AppMenuItem.whatsNew.id : nil
        guard let participation = appMenuStore.surfaceParticipation else { return }
        // The shared host renders the ring, the surface arbiter
        // suppresses overlapping HUD chrome, and the host shows the "N waiting"
        // badge. A lower-priority participant is suppressed, not dismissed,
        // and resumes when the menu closes.
        overlayStore.presentHost(MascotOverlay(
            participantID: AppMenuStore.surfaceDefinition.id
        ), participation: participation)
    }

    /// Close the app menu. The next arbiter decision selects whichever visible
    /// surface owns semantic commands.
    func closeAppMenu() {
        appMenuStore.close()
        // Drop the menu overlay; the arbiter can select any still-present
        // participant that was suppressed behind it.
        overlayStore.dismiss(participantID: AppMenuStore.surfaceDefinition.id)
    }

    /// Call once from .task {} on the menu bar view
    func start() async {
        guard !isRunning else { return }
        isRunning = true

        // DEBUG-only: write a session-start header line with
        // Masko Agent version, OS version, and the detected
        // Claude Code/Codex/Cursor/Hermes versions, so every day's
        // traffic-<date>.jsonl is self-describing.
        Task.detached(priority: .utility) {
            TrafficCapture.logSessionStart()
        }

        // Bind shared /hook dispatchers before LocalServer starts. Claude
        // Code hooks can hit /hook as soon as the server is listening, and
        // PermissionRequest must never fall through to the generic 200 OK
        // route without a transport.
        control.setActiveAgentStatsSourceAppIds(nil)
        environmentInputCoordinator.install()
        hookRouter.wire()
        startLocalServer(context: "startup")

        // Start all registered system apps with the shared event bus BEFORE
        // any await. The notification permission dialog suspends until the
        // user dismisses it.
        // A new user who fires Claude Code hooks while the dialog is on screen
        // would hit a closed port — LocalServer must be listening first.
        //
        // Registration order determines app start order. Connector transports
        // start from committed app demand after handlers are installed.
        do {
            try runtimeManager.start(bus: bus)
            sessionReconciler.start()

            installConnectorRetryObserver()
            environmentInputCoordinator.start()

            print("[masko-agent] EventBus ready")
        } catch {
            print("[masko-agent] EventBus failed to start: \(error)")
        }

        // Keep the hooks of connected agents in sync with the current app.
        // A launch never connects an agent: that is the person's click.
        // Capture any error so the Connection Doctor can surface it
        // instead of it disappearing into stderr.
        do {
            _ = try HookInstaller.syncLaunchHooks()
            lastHookInstallError = nil
        } catch {
            lastHookInstallError = error.localizedDescription
            print("[masko-agent] syncLaunchHooks failed: \(error)")
        }
        do {
            _ = try KimiHookInstaller.syncLaunchHooks()
        } catch {
            lastHookInstallError = error.localizedDescription
            print("[masko-agent] Kimi hook refresh failed: \(error)")
        }
        do {
            _ = try GrokHookInstaller.syncLaunchHooks()
        } catch {
            lastHookInstallError = error.localizedDescription
            print("[masko-agent] Grok hook refresh failed: \(error)")
        }
        do {
            _ = try OpenCodePluginInstaller.syncLaunchPlugin()
        } catch {
            lastHookInstallError = error.localizedDescription
            print("[masko-agent] OpenCode plugin refresh failed: \(error)")
        }
        // The local Masko MCP bridge, then its entry in every connected
        // agent (Claude Code was just connected by the launch sync).
        Task { await MascotMCPBridgeInstaller.syncAtLaunch() }
        // Evict cached videos older than 30 days that no installed mascot
        // uses. Installed mascots keep their files, so they keep playing
        // offline after their signed links expire.
        Task.detached(priority: .utility) {
            let footprint = MascotStore.installedMascotFootprint()
            guard let installedKeys = footprint.cacheKeys else {
                print("[masko-agent] VideoCache: eviction skipped, a mascots file could not be read")
                return
            }
            VideoCache.shared.evictStaleFiles(keeping: installedKeys)
            if let fingerprints = footprint.fingerprints {
                MascotDeliveryLibrary.shared.evictStale(keeping: fingerprints)
            }
        }

        // The shortcuts and the IDE extension check start at launch, with
        // or without a Masko account.
        hotkeyManager.start()

        // Reconcile `ideExtensionEnabled` with actual install state. For
        // users whose extension was installed from the old window (which
        // historically didn't write this flag), the flag stays
        // false and tab-precise terminal focus silently breaks. Setting
        // the flag from the live install state on every boot heals the
        // mismatch.
        //
        // Only reconcile when we have a confident input: at least one
        // IDE was detected on disk. An empty result means no IDE CLI was
        // on PATH yet (race on cold boot before the user's shell env is
        // ready), and writing `false` from that would clobber a flag the
        // user previously had set to true.
        ideExtensionStatusStore.refresh(
            reason: .startup,
            force: true,
            syncRuntimeGate: true,
            upgradeIfInstalled: true
        )

        // Reconcile sessions when app comes to foreground (crash recovery).
        // Throttled to at most once per 30 seconds because this notification fires on every
        // app switch (Cmd+Tab), not just when Masko activates.
        lifecycleCoordinator.installForegroundReconcileObserver(
            reconcileSessions: { [weak self] in
                self?.sessionReconciler.reconcileIfNeeded()
            },
            isHotkeyActive: { [weak self] in
                self?.hotkeyManager.isActive ?? true
            },
            canStartHotkey: { true },
            startHotkey: { [weak self] in
                self?.hotkeyManager.start()
            }
        )

        // Clean up on app termination to avoid zombie NWListener processes
        lifecycleCoordinator.installTerminationObserver { [weak self] in
            self?.stop()
        }

        isReady = true
        MaskoDeveloperTimeline.shared.emit(.runtimeReady, source: "app-store")
    }

    private func startLocalServer(context: String) {
        do {
            try localServer.start()
        } catch {
            print("[masko-agent] LocalServer failed to start during \(context): \(error)")
        }
    }

    /// Tear down connectors and timers to prevent zombie processes.
    ///
    /// Lifecycle contract: observers own their timers / NotificationCenter
    /// observers / DispatchSource listeners and are responsible for
    /// invalidating them in `stop()`. Called on
    /// `NSApplication.willTerminateNotification`. If a sign-out flow is
    /// ever added that cycles stop()/start(), `EnvironmentMonitor.stop()`
    /// is idempotent (guards on a `started` flag) and each observer's
    /// stop() must be safe to call twice.
    func stop() {
        lifecycleCoordinator.stop()
        installRouteCoordinator.stop()
        localServer.onConnectionDoctorReportRequested = nil
        localServer.onSessionsSnapshotRequested = nil
        localServer.onMCPRequest = nil
        #if DEBUG
        localServer.onDebugDesktopStateRequested = nil
        localServer.onDebugSurfaceCommandRequested = nil
        localServer.onDebugInteractionResponseRequested = nil
        localServer.onDebugRawInputRequested = nil
        #endif
        environmentInputCoordinator.stop()
        interactionAnalyticsCoordinator.stop()
        hotkeySyncCoordinator.stop()
        runtimeManager.stop()
        connectorRegistry.stopAll()
        if let connectorRetryObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(connectorRetryObserver)
        }
        connectorRetryObserver = nil
        localServer.stop()
        sessionReconciler.stop()
        bus.stopAll()
        sessionStore.stopTimers()
        notificationStore.stopTimers()
        hotkeyManager.stop()
    }

    private func installConnectorRetryObserver() {
        guard connectorRetryObserver == nil else { return }
        connectorRetryObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.connectorRegistry.retryInactiveDemandedConnectors()
            }
        }
    }
}

/// A failed "Repair connections" run, one line per failing part.
struct ConnectionRepairError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
