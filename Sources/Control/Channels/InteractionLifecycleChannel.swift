import Foundation

@MainActor
final class InteractionLifecycleChannel {
    private weak var backend: NotificationStore?
    private let resolver: InteractionResolutionChannel

    init(backend: NotificationStore, resolver: InteractionResolutionChannel) {
        self.backend = backend
        self.resolver = resolver
    }

    func cachePreToolUse(sessionId: String, agentId: String?, toolName: String, toolUseId: String, command: String? = nil) {
        backend?.cacheActiveInteractionPreToolUse(
            sessionId: sessionId,
            agentId: agentId,
            toolName: toolName,
            toolUseId: toolUseId,
            command: command
        )
    }

    /// `keepingQuestions` leaves question cards open: an async question
    /// (Codex Desktop) outlives the turn that asked it and closes on its
    /// answer, which arrives as UserPromptSubmit.
    func dismissForAgent(sessionId: String, agentId: String?, keepingQuestions: Bool = false) {
        guard let backend else { return }
        let matches = backend.activeInteractionIDsForAgent(sessionId: sessionId, agentId: agentId).filter { id in
            !keepingQuestions || backend.activeInteractionExecution(for: id)?.request.toolName != "AskUserQuestion"
        }
        print("[masko-agent] dismissForAgent(sid=\(sessionId), aid=\(agentId ?? "nil")) matches=\(matches.count) of \(backend.activeInteractionRequestCount) active")
        if matches.isEmpty && backend.activeInteractionRequestCount > 0 {
            for summary in backend.activeInteractionSummaries() {
                print("[masko-agent]   active row \(summary.id.uuidString.prefix(8)) sid=\(summary.sessionId ?? "nil") aid=\(summary.agentId ?? "nil")")
            }
        }
        for id in matches { resolver.silentRemove(id: id) }
    }

    func dismissByToolUseId(sessionId: String, toolUseId: String) {
        guard let backend else { return }
        print("[masko-agent] dismissByToolUseId(sid=\(sessionId), tuid=\(toolUseId)) active=\(backend.activeInteractionRequestCount)")
        if let match = backend.firstActiveInteractionID(sessionId: sessionId, toolUseId: toolUseId) {
            print("[masko-agent]   matched row \(match.id.uuidString.prefix(8)) via \(match.matchedEventToolUseId ? "request.toolUseId" : "resolvedToolUseIds")")
            resolver.silentRemove(id: match.id)
        } else {
            // The card has not been inserted yet (async-insert race). Leave a
            // tombstone so it is dropped when it lands, instead of orphaning.
            backend.recordResolvedInteractionTombstone(sessionId: sessionId, toolUseId: toolUseId)
        }
    }

    /// Closes the open card of `toolUseId`, if any. A miss leaves no
    /// tombstone: the caller saw a tool start, not an answer, and a card for
    /// that call may still arrive and must show (invariant I05).
    func dismissOpenByToolUseId(sessionId: String, toolUseId: String) {
        guard let match = backend?.firstActiveInteractionID(sessionId: sessionId, toolUseId: toolUseId) else { return }
        resolver.silentRemove(id: match.id)
    }

    /// Closes every card of the sessions, whatever agent raised it. For
    /// sessions that end without a SessionEnd hook (the reconciler found
    /// their process gone); released native prompt cards are exempt from
    /// liveness and would otherwise stay until restart (invariant I08).
    func dismissForSessions(_ sessionIds: Set<String>) {
        guard let backend, !sessionIds.isEmpty else { return }
        let matches = backend.activeInteractionSummaries().filter { summary in
            summary.sessionId.map(sessionIds.contains) ?? false
        }
        for match in matches { resolver.silentRemove(id: match.id) }
    }

    func hasActiveInteraction(sessionId: String) -> Bool {
        backend?.hasActiveInteraction(sessionId: sessionId) ?? false
    }

    func cleanupStaleInteractions() {
        backend?.cleanupStaleInteractions()
    }
}
