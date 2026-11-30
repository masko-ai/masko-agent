import Foundation

// MARK: - NotificationStore
//
// Store-backed compatibility shell for the notification subsystem:
//   - Observable notification snapshots backed by SQLite.
//   - Store-side persistence, reloads, and row mutation hooks.
//   - Compatibility backend for Control channels while live runtime state
//     moves into registries and surfaces.
//
// Views bind to `pending`, `history`, `unread` via `@Observable`.
// After any mutation, `reload()` re-reads from SQLite and assigns those
// snapshots. Cheap (3 indexed SELECTs) and trivially understandable - no
// ValueObservation, no Combine, no coalescing.
//
// On launch: reconciles any orphaned pending rows left over from a
// previous crash. Schema migrations + legacy-file cleanup are handled by
// AppDatabase; this store only owns logic, not storage plumbing.

@Observable
@MainActor
final class NotificationStore {

    // MARK: Published snapshots (SwiftUI binds here)

    private(set) var pending: [NotificationMessage] = []
    private(set) var history: [NotificationMessage] = []
    private(set) var unread: Int = 0

    /// Bumped on every successful `reload()`. Views that fetch extra data
    /// beyond what `pending`/`history` expose (e.g. the 500-row
    /// Approvals history) can bind `.task(id:)` to this to re-run on any
    /// store mutation - including archive of an already-resolved row,
    /// which doesn't change any count.
    private(set) var reloadGeneration: Int = 0
    private(set) var toastGeneration: Int = 0

    // MARK: Live in-memory state (not persisted)

    @ObservationIgnored private let activeInteractions = ActiveInteractionRegistry()
    @ObservationIgnored private lazy var interactionChannel = InteractionChannel(backend: self)
    @ObservationIgnored private lazy var interactionResolutionChannel = InteractionResolutionChannel(backend: self)
    @ObservationIgnored private lazy var interactionLifecycleChannel = InteractionLifecycleChannel(
        backend: self,
        resolver: interactionResolutionChannel
    )
    @ObservationIgnored private lazy var notificationChannel = NotificationChannel(backend: self)
    @ObservationIgnored private let interactionLifecycleEvents = ControlInteractionLifecycleEvents()

    var controlResponseResolver: InteractionResolutionChannel {
        interactionResolutionChannel
    }

    var controlInteractionLifecycle: InteractionLifecycleChannel {
        interactionLifecycleChannel
    }

    var controlInteractionChannel: InteractionChannel {
        interactionChannel
    }

    var controlNotificationChannel: NotificationChannel {
        notificationChannel
    }

    var controlInteractionLifecycleEvents: ControlInteractionLifecycleEvents {
        interactionLifecycleEvents
    }

    var controlPorts: NotificationStoreControlPorts {
        NotificationStoreControlPorts(
            responseResolver: interactionResolutionChannel,
            interactionLifecycle: interactionLifecycleChannel,
            interactionChannel: interactionChannel,
            notificationChannel: notificationChannel,
            lifecycleEvents: interactionLifecycleEvents
        )
    }

    private(set) var collapsed: Set<UUID> = []

    // MARK: Toasts (visual queue, auto-dismiss timers)

    @ObservationIgnored private let toastRuntime = ToastRuntimeRegistry()

    var toasts: [UUID: ToastState] {
        toastRuntime.toasts
    }

    var orderedToasts: [ToastState] {
        toastRuntime.orderedToasts
    }

    var oldestToastId: UUID? {
        toastRuntime.oldestToastId
    }

    // MARK: Storage

    @ObservationIgnored private var repository: NotificationRepository
    /// Checks every second for active interactions whose agent connection
    /// died, so their cards do not linger.
    @ObservationIgnored private var livenessTimer: Timer?

    // MARK: Init

    /// Production initializer - binds to the shared `AppDatabase` queue.
    convenience init() {
        self.init(database: AppDatabase.shared)
    }

    /// Test initializer - opens an isolated `masko.db` under `storageDirectory`.
    /// Equivalent to `init(database: AppDatabase(directory: storageDirectory))`.
    convenience init(storageDirectory: URL, livenessInterval: TimeInterval = 1.0) {
        self.init(database: AppDatabase(directory: storageDirectory), livenessInterval: livenessInterval)
    }

    /// Designated initializer - takes any `AppDatabase` and binds its queue.
    /// Schema is owned by `AppDatabase`; this store never migrates on its own.
    ///
    /// `livenessInterval` is how often dead agent connections are looked
    /// for: every second in the app, shorter in tests.
    init(database: AppDatabase, livenessInterval: TimeInterval = 1.0) {
        self.repository = NotificationRepository(db: database.dbQueue)
        try? repository.reconcileOrphanedPending()
        reload()
        startLivenessChecks(every: livenessInterval)
    }

    func rebind(database: AppDatabase) {
        resetActiveInteractionRuntimeForStorageBoundary()
        repository = NotificationRepository(db: database.dbQueue)
        try? repository.reconcileOrphanedPending()
        reload()
    }

    /// Mark every pending row without a live transport as `.unknown`.
    /// Safe to call any time: live transports are preserved because they
    /// still appear in the `transports` map.
    private func sweepOrphanedPending() {
        let liveIds = activeInteractions.activeTransportIDs
        do {
            let pending = try repository.activePendingRows()
            var changed = false
            for row in pending where !liveIds.contains(row.id) {
                update(id: row.id) {
                    $0.resolution = .unknown
                    $0.isActive = false
                    $0.resolvedAt = Date()
                }
                changed = true
            }
            if changed { reload() }
        } catch {
            print("[NotificationStore] sweepOrphanedPending error: \(error)")
        }
    }

    func cleanupStaleInteractions() {
        checkLiveness()
        sweepOrphanedPending()
    }

    // MARK: Add (called by InteractionChannel for active permissions)

    func prepareActiveInteraction(
        request: InteractionRequest,
        transport: ResponseTransport,
        responseHandler: InteractionResponseHandling
    ) -> ActiveInteractionPreparation? {
        // Recover tool_use_id from the cached preToolUse, if any.
        let cachedToolUseId = activeInteractions.takeCachedToolUseId(for: request)
        let admission = InteractionArbiter.resolveAdmission(
            request: request,
            cachedToolUseId: cachedToolUseId,
            activeInteractions: activeInteractions.snapshots()
        )

        let resolvedToolUseId: String?
        switch admission {
        case .accept(let acceptedToolUseId):
            resolvedToolUseId = acceptedToolUseId
        case .duplicate:
            print("[masko-agent] add() bailed - duplicate request sid=\(request.sessionId ?? "?") tool=\(request.toolName ?? "?")")
            responseHandler.resolveDuplicate(request: request)
            return nil
        }

        // The resolve for this card may have arrived before it was inserted
        // (async-insert race). If a tombstone for its id is present, the work is
        // already done - drop the card instead of orphaning it on screen.
        if let sessionId = request.sessionId,
           let resolvedToolUseId,
           activeInteractions.consumeResolvedToolUseTombstone(sessionId: sessionId, toolUseId: resolvedToolUseId) {
            print("[masko-agent] add() bailed - resolved before insert (tombstone) sid=\(sessionId) tuid=\(resolvedToolUseId)")
            responseHandler.resolveDuplicate(request: request)
            return nil
        }

        guard let message = ActiveInteractionNotificationFactory.makeMessage(for: request) else {
            print("[masko-agent] add() bailed - active interaction message returned nil for \(request.toolName ?? "?")")
            return nil
        }
        return ActiveInteractionPreparation(
            request: request,
            message: message,
            resolvedToolUseId: resolvedToolUseId,
            responseHandler: responseHandler
        )
    }

    func persistActiveInteraction(_ preparation: ActiveInteractionPreparation, transport: ResponseTransport) {
        let request = preparation.request
        let message = preparation.message
        let resolvedToolUseId = preparation.resolvedToolUseId

        activeInteractions.insert(
            id: message.id,
            request: request,
            transport: transport,
            resolvedToolUseId: resolvedToolUseId,
            responseHandler: preparation.responseHandler
        )
        print("[masko-agent] add() WROTE activeRequests[\(message.id.uuidString.prefix(8))], new count=\(activeInteractions.requestCount)")

        save(message)
        reload()

        emitActiveInteractionContentChanged()

        print("[masko-agent] Permission added: \(request.toolName ?? "unknown") toolUseId=\(resolvedToolUseId ?? "nil") id=\(message.id.uuidString.prefix(8)) sid=\(request.sessionId ?? "?") transportAlive=\(transport.isAlive)")
    }

    func activeInteractionRemoteClosed(id: UUID) {
        interactionResolutionChannel.activeInteractionRemoteClosed(id: id)
    }

    var activeInteractionDisplays: [ActiveInteractionDisplay] {
        pending.compactMap { activeRequestDisplay(for: $0.id, notification: $0) }
    }

    func activeInteractionDisplay(for id: UUID) -> ActiveInteractionDisplay? {
        guard let message = pending.first(where: { $0.id == id }) else { return nil }
        return activeRequestDisplay(for: id, notification: message)
    }

    private func activeRequestDisplay(for id: UUID, notification: NotificationMessage) -> ActiveInteractionDisplay? {
        activeInteractions.pendingDisplay(for: id, message: notification)
    }

    // MARK: Show toast (called by NotificationChannel)

    func persistToastNotification(_ delivery: ToastNotificationDelivery) {
        toastRuntime.show(delivery) { [weak self] id in
            self?.dismissToastNotification(id: id)
        }
        toastGeneration &+= 1
        save(delivery.message)
        reload()
        emitToastVisibilityChanged()
    }

    func dismissToastNotification(id: UUID) {
        guard toastRuntime.dismiss(id: id) else { return }
        toastGeneration &+= 1
        emitToastVisibilityChanged()
    }

    func dismissToastNotificationsForSession(_ sessionId: String) {
        if toastRuntime.dismissForSession(sessionId) {
            toastGeneration &+= 1
            emitToastVisibilityChanged()
        }
    }

    var activeInteractionRequestCount: Int {
        activeInteractions.requestCount
    }

    var activeInteractionTransportCount: Int {
        activeInteractions.transportCount
    }

    var resolvableActiveInteractionIDs: [UUID] {
        pending.map(\.id)
    }

    func activeInteractionExecution(for id: UUID) -> ActiveInteractionExecution? {
        activeInteractions.entry(for: id)?.execution
    }

    func activeInteractionIDsForAgent(sessionId: String, agentId: String?) -> [UUID] {
        activeInteractions.matchingIDsForAgent(sessionId: sessionId, agentId: agentId)
    }

    func activeInteractionSummaries() -> [(id: UUID, sessionId: String?, agentId: String?)] {
        activeInteractions.activeRequestSummaries()
    }

    func firstActiveInteractionID(sessionId: String, toolUseId: String) -> (id: UUID, matchedEventToolUseId: Bool)? {
        activeInteractions.firstMatchingID(sessionId: sessionId, toolUseId: toolUseId)
    }

    func hasActiveInteraction(sessionId: String) -> Bool {
        activeInteractions.hasActiveInteraction(sessionId: sessionId)
    }

    func activeInteractionReleasePreviewIsActive(for id: UUID) -> Bool {
        activeInteractions.releasePreviewIsActive(for: id)
    }

    func markActiveInteractionReleasePreviewActive(for id: UUID) {
        activeInteractions.markReleasePreviewActive(for: id)
    }

    func removeActiveInteractionRuntimeState(for id: UUID) {
        activeInteractions.removeRuntimeState(for: id)
    }

    func removeCollapsedInteraction(id: UUID) {
        collapsed.remove(id)
    }

    func collapseInteraction(id: UUID) {
        guard activeInteractions.entry(for: id) != nil else { return }
        collapsed.insert(id)
    }

    func expandInteraction(id: UUID) {
        collapsed.remove(id)
    }

    func completeInteractionRow(id: UUID, outcome: ResolutionOutcome, markRead: Bool) {
        update(id: id) {
            $0.resolution = outcome
            $0.resolvedAt = Date()
            if markRead {
                $0.isRead = true
                $0.readAt = $0.readAt ?? Date()
            }
            $0.isActive = false
        }
    }

    func interactionMutationDidComplete() {
        reload()
        emitActiveInteractionContentChanged()
    }

    func interactionDidResolve(resolution: InteractionResolution, outcome: ResolutionOutcome) {
        interactionLifecycleEvents.emitResolved(resolution: resolution, outcome: outcome)
    }

    // MARK: PreToolUse correlation cache

    func cacheActiveInteractionPreToolUse(sessionId: String, agentId: String?, toolName: String, toolUseId: String, command: String?) {
        activeInteractions.cachePreToolUse(
            sessionId: sessionId,
            agentId: agentId,
            toolName: toolName,
            toolUseId: toolUseId,
            command: command
        )
    }

    func recordResolvedInteractionTombstone(sessionId: String, toolUseId: String) {
        activeInteractions.recordResolvedToolUseTombstone(sessionId: sessionId, toolUseId: toolUseId)
    }

    // MARK: View helpers

    func interactionState(for id: UUID) -> RequestInteractionState {
        activeInteractions.interactionState(for: id)
    }

    /// Live entry ids, and the ids holding runtime state, for the invariant tests.
    var activeInteractionIDsForTesting: Set<UUID> { activeInteractions.activeTransportIDs }
    var activeInteractionRuntimeStateIDsForTesting: Set<UUID> { activeInteractions.runtimeStateIDsForTesting }

    // MARK: Query helpers

    func totalCount() -> Int {
        repository.totalCount()
    }

    func latest() -> NotificationMessage? {
        repository.latest()
    }

    // MARK: Feed display

    /// Full feed for list views. pending + history.
    var notifications: [NotificationMessage] { pending + history }

    // MARK: Reload (reads the 4 snapshots from SQLite)

    private func reload() {
        do {
            let snapshots = try repository.loadSnapshots()
            self.pending = snapshots.pending
            self.history = snapshots.history
            self.unread = snapshots.unread
            self.reloadGeneration &+= 1
        } catch {
            print("[NotificationStore] reload error: \(error)")
        }
    }

    // MARK: Private write helpers

    private func save(_ message: NotificationMessage) {
        do {
            try repository.save(message)
        } catch {
            print("[NotificationStore] save failed: \(error)")
        }
    }

    private func update(id: UUID, _ mutate: (inout NotificationMessage) -> Void) {
        do {
            try repository.update(id: id, mutate)
        } catch {
            print("[NotificationStore] update failed: \(error)")
        }
    }

    // MARK: Liveness

    private func startLivenessChecks(every interval: TimeInterval) {
        livenessTimer?.invalidate()
        livenessTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkLiveness() }
        }
    }

    private func checkLiveness() {
        let dead = activeInteractions.deadTransportIDs()
        for id in dead { interactionResolutionChannel.silentRemove(id: id) }
    }

    /// Called by AppStore.stop() on app termination.
    func stopTimers() {
        livenessTimer?.invalidate()
        livenessTimer = nil
        toastRuntime.clear()
        resetActiveInteractionRuntimeForStorageBoundary()
    }

    /// Account-owned notification rows are bound to one SQLite database.
    /// Runtime transports are not. When the store switches databases during
    /// sign-in/sign-out, resolve and drop the live transports before rebinding
    /// so approvals from the previous account cannot leak into the next setup.
    private func resetActiveInteractionRuntimeForStorageBoundary() {
        let drained = activeInteractions.drainForShutdown()
        for interaction in drained {
            update(id: interaction.id) { $0.resolution = .unknown; $0.isActive = false; $0.resolvedAt = Date() }
        }
        collapsed.removeAll()
        if !drained.isEmpty {
            reload()
            emitActiveInteractionContentChanged()
        }
        // Each card ends like any other removal, so the caller parked on it
        // resumes and its app clears the attention it holds (invariant I02).
        for interaction in drained {
            let resolution = interaction.execution.resolution
            InteractionEnding.removed.reporting(for: resolution.requestId) {
                interactionDidResolve(resolution: resolution, outcome: .unknown)
            }
        }
    }

    private func emitActiveInteractionContentChanged() {
        interactionLifecycleEvents.emitActiveRequestsChanged()
        interactionLifecycleEvents.emitActiveRequestCountChanged()
        interactionLifecycleEvents.emitVisibleContentChanged()
    }

    private func emitToastVisibilityChanged() {
        interactionLifecycleEvents.emitVisibleContentChanged()
        interactionLifecycleEvents.emitToastVisibilityChanged()
    }
}
