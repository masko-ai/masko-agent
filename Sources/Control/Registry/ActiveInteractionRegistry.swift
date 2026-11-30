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

@MainActor
final class ActiveInteractionRegistry {
    /// One record per live interaction. Interaction states and released
    /// native prompt previews are kept only for ids that have a record.
    private var entries: [UUID: ActiveInteraction] = [:]
    private var interactionStates: [UUID: RequestInteractionState] = [:]
    private var releasedNativePromptPreviews: Set<UUID> = []
    /// PreToolUse ids not yet taken by a card, oldest first, per session,
    /// agent and tool, each with the command it ran (empty when it sent none).
    private var preToolUseCache: [String: [(toolUseId: String, command: String)]] = [:]
    private var preToolUseCacheCount = 0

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
        if preToolUseCacheCount >= 256 {
            preToolUseCache.removeAll()
            preToolUseCacheCount = 0
        }
        // A queue, not one slot: concurrent same-tool calls (Codex shell
        // bursts, two identical commands) each keep their own id.
        preToolUseCache[preToolUseKey(sessionId: sessionId, agentId: agentId, toolName: toolName), default: []]
            .append((toolUseId, command ?? ""))
        preToolUseCacheCount += 1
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

    /// The id of this request's own PreToolUse: the oldest cached call with
    /// the same command. A request with a command never takes the id of a
    /// call that ran another command; its own PreToolUse may simply not have
    /// arrived yet (PreToolUse hooks are async), and a card without an id is
    /// better than one dismissed by another call's result (invariant I04).
    func takeCachedToolUseId(for request: InteractionRequest) -> String? {
        guard request.toolUseId == nil,
              let sessionId = request.sessionId,
              let toolName = request.toolName else {
            return nil
        }
        let key = preToolUseKey(sessionId: sessionId, agentId: request.agentId, toolName: toolName)
        guard var queue = preToolUseCache[key], !queue.isEmpty else { return nil }
        let command = request.toolInput?["command"]?.value as? String ?? ""
        let index = command.isEmpty
            ? queue.indices.first
            : queue.firstIndex { $0.command == command } ?? queue.firstIndex { $0.command.isEmpty }
        guard let index else { return nil }
        let taken = queue.remove(at: index)
        preToolUseCache[key] = queue.isEmpty ? nil : queue
        preToolUseCacheCount -= 1
        return taken.toolUseId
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

    func releasePreviewIsActive(for id: UUID) -> Bool {
        releasedNativePromptPreviews.contains(id)
    }

    func markReleasePreviewActive(for id: UUID) {
        guard entries[id] != nil else { return }
        releasedNativePromptPreviews.insert(id)
    }

    func removeRuntimeState(for id: UUID) {
        interactionStates.removeValue(forKey: id)
        releasedNativePromptPreviews.remove(id)
        entries.removeValue(forKey: id)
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

    /// The shared state of a live card. A view that reads it again after
    /// the card left (a re-render during its exit animation) gets a throwaway
    /// state, so nothing is kept for an id without an entry (invariant I28).
    func interactionState(for id: UUID) -> RequestInteractionState {
        if let state = interactionStates[id] { return state }
        let state = RequestInteractionState()
        if entries[id] != nil {
            interactionStates[id] = state
        }
        return state
    }

    /// Ids that hold an interaction state or a released preview, for the
    /// invariant tests.
    var runtimeStateIDsForTesting: Set<UUID> {
        Set(interactionStates.keys).union(releasedNativePromptPreviews)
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

    /// Cancels every live transport and clears the registry. Returns the
    /// interactions that were live.
    func drainForShutdown() -> [ActiveInteraction] {
        let drained = Array(entries.values)
        for entry in entries.values {
            entry.transport.cancel()
        }

        entries.removeAll()
        interactionStates.removeAll()
        releasedNativePromptPreviews.removeAll()
        preToolUseCache.removeAll()
        preToolUseCacheCount = 0
        resolvedToolUseTombstones.removeAll()

        return drained
    }

    private func preToolUseKey(sessionId: String, agentId: String?, toolName: String) -> String {
        "\(sessionId)|\(agentId ?? "")|\(toolName)"
    }

    private func tombstoneKey(sessionId: String, toolUseId: String) -> String {
        "\(sessionId)|\(toolUseId)"
    }

}
