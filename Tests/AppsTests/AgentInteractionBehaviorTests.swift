import Foundation
import Testing
@testable import masko

@Suite("Agent interaction behavior")
@MainActor
struct AgentInteractionBehaviorTests {
    @Test("every agent App requests Attention while a question is open")
    func everyAgentAppRequestsAttention() async {
        let apps: [any MaskoAgentSystemApp] = [
            AgentSystemApp(spec: .codex),
            AgentSystemApp(spec: .claudeCode),
            AgentSystemApp(spec: .cursor),
            AgentSystemApp(spec: .grokBuild),
            AgentSystemApp(spec: .hermes),
            AgentSystemApp(spec: .kimiCode),
            AgentSystemApp(spec: .openCode),
        ]

        for app in apps {
            let spy = AppSpy()
            let context = makeContext(spy: spy, appId: app.id)
            let interaction = ConnectorInteraction(
                sourceId: app.id,
                request: InteractionRequest(
                    agentEvent: AgentEvent(hookEventName: "PermissionRequest")
                ),
                transport: AgentInteractionNoOpTransport()
            )

            await app.onConnectorInteraction(
                interaction,
                from: app.id,
                context: context
            )

            #expect(
                spy.behaviorRequests.map(\.family) == [.attention],
                "\(app.id) must request Attention, never Held Contact, for a question"
            )
            #expect(
                spy.clearedInputIds.count == 1,
                "\(app.id) must clear Attention when the question closes"
            )
            #expect(spy.actionRequests.isEmpty)
        }
    }
}

@MainActor
private final class AgentInteractionNoOpTransport: @preconcurrency ResponseTransport {
    let capabilities: Set<ResponseCapability> = []
    let isAlive = true

    func sendDecision(_ decision: PermissionDecision) {}
    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {}
    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {}
    func sendChoice(label: String?, text: String?) {}
    func cancel() {}
    func onRemoteClose(_ handler: @escaping () -> Void) {}
}
