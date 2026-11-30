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

    func dismissForAgent(sessionId: String, agentId: String?) {
        guard let backend else { return }
        let matches = backend.activeInteractionIDsForAgent(sessionId: sessionId, agentId: agentId)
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

    func hasActiveInteraction(sessionId: String) -> Bool {
        backend?.hasActiveInteraction(sessionId: sessionId) ?? false
    }

    func cleanupStaleInteractions() {
        backend?.cleanupStaleInteractions()
    }
}
