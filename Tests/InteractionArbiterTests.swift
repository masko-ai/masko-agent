import Foundation
import Testing
@testable import masko

struct InteractionArbiterTests {
    @Test func acceptsRequestWithoutSession() {
        let decision = InteractionArbiter.resolveAdmission(
            request: request(sessionId: nil, toolUseId: nil),
            cachedToolUseId: "cached-tool",
            activeInteractions: []
        )

        #expect(decision == .accept(resolvedToolUseId: "cached-tool"))
    }

    @Test func prefersRequestToolUseIdOverCachedToolUseId() {
        let decision = InteractionArbiter.resolveAdmission(
            request: request(toolUseId: "request-tool"),
            cachedToolUseId: "cached-tool",
            activeInteractions: []
        )

        #expect(decision == .accept(resolvedToolUseId: "request-tool"))
    }

    @Test func rejectsDuplicateResolvedToolUseId() {
        let existing = ActiveInteractionSnapshot(
            id: UUID(),
            request: request(toolUseId: nil),
            resolvedToolUseId: "tool-1"
        )

        let decision = InteractionArbiter.resolveAdmission(
            request: request(toolUseId: "tool-1"),
            cachedToolUseId: nil,
            activeInteractions: [existing]
        )

        #expect(decision == .duplicate)
    }

    @Test func rejectsDuplicateRequestToolUseId() {
        let existing = ActiveInteractionSnapshot(
            id: UUID(),
            request: request(toolUseId: "tool-1"),
            resolvedToolUseId: nil
        )

        let decision = InteractionArbiter.resolveAdmission(
            request: request(toolUseId: nil),
            cachedToolUseId: "tool-1",
            activeInteractions: [existing]
        )

        #expect(decision == .duplicate)
    }

    @Test func rejectsDuplicateCanonicalInputSignature() {
        let existing = ActiveInteractionSnapshot(
            id: UUID(),
            request: request(toolInput: [
                "b": AnyCodable(2),
                "a": AnyCodable("one")
            ]),
            resolvedToolUseId: nil
        )

        let decision = InteractionArbiter.resolveAdmission(
            request: request(toolInput: [
                "a": AnyCodable("one"),
                "b": AnyCodable(2)
            ]),
            cachedToolUseId: nil,
            activeInteractions: [existing]
        )

        #expect(decision == .duplicate)
    }

    @Test func acceptsSameInputFromDifferentSession() {
        let existing = ActiveInteractionSnapshot(
            id: UUID(),
            request: request(sessionId: "other-session", toolInput: ["a": AnyCodable("one")]),
            resolvedToolUseId: nil
        )

        let decision = InteractionArbiter.resolveAdmission(
            request: request(toolInput: ["a": AnyCodable("one")]),
            cachedToolUseId: nil,
            activeInteractions: [existing]
        )

        #expect(decision == .accept(resolvedToolUseId: nil))
    }

    private func request(
        sessionId: String? = "session-1",
        agentId: String? = "agent-1",
        toolName: String? = "Bash",
        toolInput: [String: AnyCodable]? = ["command": AnyCodable("make test")],
        toolUseId: String? = nil
    ) -> InteractionRequest {
        InteractionRequest(
            id: UUID(),
            sessionId: sessionId,
            agentId: agentId,
            toolName: toolName,
            toolInput: toolInput,
            toolUseId: toolUseId,
            assistantDisplayName: "Agent"
        )
    }
}
