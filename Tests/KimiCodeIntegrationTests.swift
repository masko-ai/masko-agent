import Foundation
import Testing
@testable import masko

@Suite("Kimi Code integration")
struct KimiCodeIntegrationTests {
    @Test("permission payload decodes tool_call_id and action")
    func permissionPayloadDecodesToolCallIdAndAction() throws {
        let payload = """
        {
          "hook_event_name": "PermissionRequest",
          "session_id": "session-1",
          "source": "kimi-code",
          "tool_call_id": "call-bash",
          "tool_name": "Bash",
          "action": "Run command",
          "tool_input": { "command": "pwd" }
        }
        """

        let event = try JSONDecoder().decode(AgentEvent.self, from: Data(payload.utf8))
        #expect(event.assistantClientKind == .kimiCode)
        #expect(event.toolUseId == "call-bash")
        #expect(event.message == "Run command")
    }

    @Test("interrupt maps session to idle")
    func interruptMapsSessionToIdle() throws {
        let payload = """
        {
          "hook_event_name": "Interrupt",
          "session_id": "session-escape",
          "source": "kimi-code",
          "reason": "user_cancelled",
          "turn_id": 3,
          "shell_pid": 123
        }
        """
        let event = try JSONDecoder().decode(AgentEvent.self, from: Data(payload.utf8))

        let mapped = AgentEventLifecycleMapper.sessionEvent(
            from: event,
            policy: .kimiCode
        )
        #expect(event.taskId == "3")
        #expect(mapped?.kind == .idle)
    }

    @Test("numeric Kimi turn id decodes when a turn starts")
    func numericTurnIdDecodesWhenTurnStarts() throws {
        let payload = """
        {
          "hook_event_name": "TurnStarted",
          "session_id": "session-escape",
          "source": "kimi-code",
          "turn_id": 3,
          "shell_pid": 123
        }
        """
        let event = try JSONDecoder().decode(AgentEvent.self, from: Data(payload.utf8))
        let mapped = AgentEventLifecycleMapper.sessionEvent(
            from: event,
            policy: .kimiCode
        )

        #expect(event.taskId == "3")
        #expect(mapped?.kind == .running)
    }

    @Test("Kimi compatibility review follows the tested CLI version")
    func compatibilityReviewUsesTestedVersion() {
        #expect(KimiCodeCompatibility.testedVersion == "0.36.1")
        #expect(!KimiCodeCompatibility.requiresReview(installedVersion: "0.36.1"))
        #expect(KimiCodeCompatibility.requiresReview(installedVersion: "0.37.0"))
        #expect(!KimiCodeCompatibility.requiresReview(installedVersion: "not-detected"))
    }

    @Test("source accepts only Kimi events")
    @MainActor
    func sourceAcceptsOnlyKimiEvents() {
        let source = KimiCodeSource()
        #expect(source.acceptsHook(AgentEvent(
            hookEventName: "SessionStart",
            source: "kimi-code"
        )))
        #expect(!source.acceptsHook(AgentEvent(
            hookEventName: "SessionStart",
            source: "codex-cli"
        )))
    }

    @Test("AskUserQuestion PreToolUse becomes a terminal-backed interaction")
    @MainActor
    func askUserQuestionBecomesInteraction() async {
        let source = KimiCodeSource()
        var receivedInteraction: ConnectorInteraction?
        source.onInteraction = { interaction in
            receivedInteraction = interaction
        }

        let questions: [[String: Any]] = [[
            "question": "Which target?",
            "header": "Deploy",
            "options": [
                ["label": "Staging", "description": "Deploy safely first"],
                ["label": "Production", "description": "Deploy to users"],
            ],
        ]]
        source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.preToolUse.rawValue,
            sessionId: "session-kimi-question",
            cwd: "/tmp/masko-core",
            toolName: "AskUserQuestion",
            toolInput: ["questions": AnyCodable(questions)],
            toolUseId: "AskUserQuestion_0",
            source: "kimi-code",
            terminalPid: 123,
            shellPid: 456
        ))

        await Task.yield()

        let interaction = receivedInteraction
        #expect(interaction != nil)
        #expect(interaction?.sourceId == "kimi-code-hooks")
        #expect(interaction?.request.toolName == "AskUserQuestion")
        #expect(interaction?.request.toolUseId == "AskUserQuestion_0")
        #expect(interaction?.request.parsedQuestions?.first?.question == "Which target?")
        #expect(interaction?.transport.capabilities == [.openTerminal])
    }

    @Test("ordinary Kimi PreToolUse remains passive")
    @MainActor
    func ordinaryPreToolUseRemainsPassive() async {
        let source = KimiCodeSource()
        var interactionCount = 0
        source.onInteraction = { _ in interactionCount += 1 }

        source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.preToolUse.rawValue,
            sessionId: "session-kimi-shell",
            toolName: "Shell",
            toolUseId: "shell-1",
            source: "kimi-code"
        ))

        await Task.yield()
        #expect(interactionCount == 0)
    }
}
