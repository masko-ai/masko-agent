import Foundation

extension InteractionRequest {
    init(agentEvent event: AgentEvent) {
        self.init(
            id: event.id,
            sessionId: event.sessionId,
            agentId: event.agentId,
            toolName: event.toolName,
            toolInput: event.toolInput,
            toolUseId: event.toolUseId,
            permissionSuggestions: event.permissionSuggestions,
            terminalPid: event.terminalPid,
            shellPid: event.shellPid,
            projectDir: event.cwd,
            projectName: event.projectName,
            source: event.source,
            notificationType: event.notificationType,
            title: event.title,
            message: event.message,
            transcriptPath: event.transcriptPath,
            receivedAt: event.receivedAt,
            assistantDisplayName: event.assistantDisplayName,
            prefersNewestInteractiveCodexProcess: event.assistantClientKind == .codexDesktop
        )
    }
}
