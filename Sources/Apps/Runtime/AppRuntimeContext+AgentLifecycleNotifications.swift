import Foundation

@MainActor
extension AppRuntimeContext {
    func showAgentLifecycleToastIfNeeded(for event: AgentEvent, sourceId: String) {
        let title = event.sessionId.flatMap { id in
            agent.sessions.currentActivity().first { $0.sessionId == id }?.title
        }
        agent.lifecycle.handle(AgentLifecycleInput(
            agentEvent: event,
            sourceId: sourceId,
            title: title,
            hasActivePermissionRequest: agent.permissions.hasActivePermissionRequest(event.sessionId ?? "")
        ))
    }
}
