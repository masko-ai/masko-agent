import Foundation

struct ActiveInteraction {
    let id: UUID
    let request: InteractionRequest
    let transport: ResponseTransport
    let resolvedToolUseId: String?
    let responseHandler: InteractionResponseHandling

    init(
        id: UUID,
        request: InteractionRequest,
        transport: ResponseTransport,
        resolvedToolUseId: String?,
        responseHandler: InteractionResponseHandling
    ) {
        self.id = id
        self.request = request
        self.transport = transport
        self.resolvedToolUseId = resolvedToolUseId
        self.responseHandler = responseHandler
    }
}

struct PluginAskState {
    let id: UUID
    let pluginId: String
    let transport: ResponseTransport
    let receivedAt: Date
    let payload: AskPayload
    let message: NotificationMessage
}

struct ActiveInteractionShutdownDrain {
    let askIDs: [UUID]
    let activeTransportIDs: [UUID]

    var isEmpty: Bool {
        askIDs.isEmpty && activeTransportIDs.isEmpty
    }
}

@MainActor
final class ActiveInteractionRegistry {
    /// One record per live interaction. Interaction states and released
    /// native prompt previews stay separate: a view can read an interaction
    /// state before its record exists, and the preview set outlives nothing.
    private var entries: [UUID: ActiveInteraction] = [:]
    private var interactionStates: [UUID: RequestInteractionState] = [:]
    private var releasedNativePromptPreviews: Set<UUID> = []
    private var preToolUseCache: [String: String] = [:]
    private var asks: [UUID: PluginAskState] = [:]

    /// Short-lived markers for `(sessionId, toolUseId)` pairs whose dismiss
    /// arrived BEFORE the card was inserted (the async-insert race). When a
    /// card with a tombstoned id is about to be admitted, it is dropped instead
    /// of shown, so the ordering of dismiss-vs-insert no longer matters.
    /// Single-use and TTL-bounded so a re-used call id in a later turn (or a
    /// dismiss that never gets a card) cannot suppress a legitimate prompt.
    private var resolvedToolUseTombstones: [String: Date] = [:]
    private static let tombstoneTTL: TimeInterval = 3

    var activeTransportIDs: Set<UUID> {
        Set(entries.keys)
    }

    var requestCount: Int {
        entries.count
    }

    var transportCount: Int {
        entries.count
    }

    func cachePreToolUse(sessionId: String, agentId: String?, toolName: String, toolUseId: String, command: String? = nil) {
        if preToolUseCache.count >= 256 { preToolUseCache.removeAll() }
        // Primary: a command-specific key so concurrent same-tool calls do not
        // collide. Fallback: the tool-only key (original behaviour) so recovery
        // still works if the PermissionRequest cannot supply a matching command.
        preToolUseCache[preToolUseKey(sessionId: sessionId, agentId: agentId, toolName: toolName, command: command)] = toolUseId
        if command?.isEmpty == false {
            preToolUseCache[preToolUseKey(sessionId: sessionId, agentId: agentId, toolName: toolName, command: nil)] = toolUseId
        }
    }

    /// Record that a dismiss for `(sessionId, toolUseId)` matched no active
    /// card. Call this only from the id-bearing dismiss miss-branch - never for
    /// the agent-scoped dismiss, whose key is not unique enough to tombstone.
    func recordResolvedToolUseTombstone(sessionId: String, toolUseId: String, at now: Date = Date()) {
        pruneExpiredTombstones(now: now)
        if resolvedToolUseTombstones.count >= 256 { resolvedToolUseTombstones.removeAll() }
        resolvedToolUseTombstones[tombstoneKey(sessionId: sessionId, toolUseId: toolUseId)] = now
    }

    /// Consume a tombstone for `(sessionId, toolUseId)`. Returns true (and the
    /// caller should DROP the card) only if a tombstone exists and is within the
    /// TTL. The entry is always removed, so it can suppress at most one card.
    func consumeResolvedToolUseTombstone(sessionId: String, toolUseId: String, now: Date = Date()) -> Bool {
        guard let stampedAt = resolvedToolUseTombstones.removeValue(
            forKey: tombstoneKey(sessionId: sessionId, toolUseId: toolUseId)
        ) else {
            return false
        }
        return now.timeIntervalSince(stampedAt) <= Self.tombstoneTTL
    }

    private func pruneExpiredTombstones(now: Date) {
        resolvedToolUseTombstones = resolvedToolUseTombstones.filter {
            now.timeIntervalSince($0.value) <= Self.tombstoneTTL
        }
    }

    func takeCachedToolUseId(for request: InteractionRequest) -> String? {
        guard request.toolUseId == nil,
              let sessionId = request.sessionId,
              let toolName = request.toolName else {
            return nil
        }
        let command = request.toolInput?["command"]?.value as? String
        // Prefer the command-specific entry; fall back to the tool-only key so a
        // request whose command does not line up still recovers an id (matching
        // the original, pre-command-key behaviour).
        if let id = preToolUseCache.removeValue(
            forKey: preToolUseKey(sessionId: sessionId, agentId: request.agentId, toolName: toolName, command: command)
        ) {
            return id
        }
        return preToolUseCache.removeValue(
            forKey: preToolUseKey(sessionId: sessionId, agentId: request.agentId, toolName: toolName, command: nil)
        )
    }

    func snapshots() -> [ActiveInteractionSnapshot] {
        entries.values.map { entry in
            ActiveInteractionSnapshot(
                id: entry.id,
                request: entry.request,
                resolvedToolUseId: entry.resolvedToolUseId
            )
        }
    }

    func insert(
        id: UUID,
        request: InteractionRequest,
        transport: ResponseTransport,
        resolvedToolUseId: String?,
        responseHandler: InteractionResponseHandling
    ) {
        entries[id] = ActiveInteraction(
            id: id,
            request: request,
            transport: transport,
            resolvedToolUseId: resolvedToolUseId,
            responseHandler: responseHandler
        )
    }

    func entry(for id: UUID) -> ActiveInteraction? {
        entries[id]
    }

    func request(for id: UUID) -> InteractionRequest? {
        entries[id]?.request
    }

    func transport(for id: UUID) -> ResponseTransport? {
        entries[id]?.transport
    }

    func releasePreviewIsActive(for id: UUID) -> Bool {
        releasedNativePromptPreviews.contains(id)
    }

    func markReleasePreviewActive(for id: UUID) {
        releasedNativePromptPreviews.insert(id)
    }

    func removeRuntimeState(for id: UUID) {
        interactionStates.removeValue(forKey: id)
        releasedNativePromptPreviews.remove(id)
        entries.removeValue(forKey: id)
    }

    func matchingIDsForSession(_ sessionId: String) -> [UUID] {
        entries.values.compactMap { entry in
            entry.request.sessionId == sessionId ? entry.id : nil
        }
    }

    func matchingIDsForAgent(sessionId: String, agentId: String?) -> [UUID] {
        entries.values.compactMap { entry in
            entry.request.sessionId == sessionId && entry.request.agentId == agentId ? entry.id : nil
        }
    }

    func activeRequestSummaries() -> [(id: UUID, sessionId: String?, agentId: String?)] {
        entries.values.map { entry in
            (id: entry.id, sessionId: entry.request.sessionId, agentId: entry.request.agentId)
        }
    }

    func firstMatchingID(sessionId: String, toolUseId: String) -> (id: UUID, matchedEventToolUseId: Bool)? {
        for entry in entries.values {
            let request = entry.request
            if request.sessionId == sessionId,
               request.toolUseId == toolUseId || entry.resolvedToolUseId == toolUseId {
                return (id: entry.id, matchedEventToolUseId: request.toolUseId == toolUseId)
            }
        }
        return nil
    }

    func hasActiveInteraction(sessionId: String) -> Bool {
        entries.values.contains { $0.request.sessionId == sessionId }
    }

    func interactionState(for id: UUID) -> RequestInteractionState {
        if let state = interactionStates[id] { return state }
        let state = RequestInteractionState()
        interactionStates[id] = state
        return state
    }

    func pendingDisplay(for id: UUID, message: NotificationMessage) -> ActiveInteractionDisplay? {
        guard let entry = entry(for: id) else { return nil }
        return entry.display(notification: message)
    }

    func deadTransportIDs() -> [UUID] {
        entries.values.compactMap { entry -> UUID? in
            if releasedNativePromptPreviews.contains(entry.id) { return nil }
            return entry.transport.isAlive ? nil : entry.id
        }
    }

    func drainForShutdown() -> ActiveInteractionShutdownDrain {
        let askIDs = Array(asks.keys)
        for ask in asks.values {
            ask.transport.cancel()
        }

        let activeTransportIDs = Array(entries.keys)
        for entry in entries.values {
            entry.transport.cancel()
        }

        asks.removeAll()
        entries.removeAll()
        interactionStates.removeAll()
        releasedNativePromptPreviews.removeAll()
        preToolUseCache.removeAll()
        resolvedToolUseTombstones.removeAll()

        return ActiveInteractionShutdownDrain(
            askIDs: askIDs,
            activeTransportIDs: activeTransportIDs
        )
    }

    func insertAsk(
        id: UUID,
        pluginId: String,
        transport: ResponseTransport,
        receivedAt: Date,
        payload: AskPayload,
        message: NotificationMessage
    ) {
        asks[id] = PluginAskState(
            id: id,
            pluginId: pluginId,
            transport: transport,
            receivedAt: receivedAt,
            payload: payload,
            message: message
        )
    }

    func askState(for id: UUID) -> PluginAskState? {
        asks[id]
    }

    func removeAsk(id: UUID) -> PluginAskState? {
        asks.removeValue(forKey: id)
    }

    func orderedAsks() -> [PluginAskState] {
        asks.values.sorted { $0.receivedAt < $1.receivedAt }
    }

    private func preToolUseKey(sessionId: String, agentId: String?, toolName: String, command: String?) -> String {
        // Include the command so concurrent same-tool calls (Codex shell bursts
        // are all agent=nil, toolName="Bash") do not collide on one key and
        // overwrite each other's cached tool-use id. The command is hashed to a
        // fixed-length token - matching is in-process so the hash is stable, and
        // an empty command falls back to the tool-only key (unchanged behaviour).
        let commandToken = (command?.isEmpty == false) ? String(command!.hashValue) : ""
        return "\(sessionId)|\(agentId ?? "")|\(toolName)|\(commandToken)"
    }

    private func tombstoneKey(sessionId: String, toolUseId: String) -> String {
        "\(sessionId)|\(toolUseId)"
    }

}
