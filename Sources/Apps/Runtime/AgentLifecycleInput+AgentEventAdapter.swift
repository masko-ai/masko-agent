import Foundation

extension AgentLifecycleInput {
    init(
        agentEvent event: AgentEvent,
        sourceId: String? = nil,
        title: String? = nil,
        hasActivePermissionRequest: Bool
    ) {
        self.init(
            kind: Self.kind(for: event),
            sessionId: event.sessionId ?? "unknown-session",
            source: sourceId ?? event.source ?? event.agentId ?? "agent-lifecycle",
            projectName: event.projectName,
            title: title ?? event.hostSessionId.flatMap { ClaudeDesktopSession.title(hostSessionId: $0) },
            hasActivePermissionRequest: hasActivePermissionRequest,
            accountBadge: ClaudeAccountRegistry.badge(forTranscriptPath: event.transcriptPath)
        )
    }

    private static func kind(for event: AgentEvent) -> Kind {
        guard let eventType = event.eventType else { return .other }

        switch eventType {
        case .userPromptSubmit, .turnStarted:
            return .started
        case .interrupt:
            return .interrupted
        case .stop where event.reason != "interrupted":
            return .completed
        case .stop:
            return .interrupted
        case .stopFailure:
            return .failed
        default:
            return .other
        }
    }
}
