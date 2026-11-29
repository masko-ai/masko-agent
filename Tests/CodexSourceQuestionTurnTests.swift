import Foundation
import Testing
@testable import masko

/// ``CodexSource`` behavior for turns that end on a question and for
/// Codex Desktop's async question receipts, on the hook path and the
/// session-log path.
@MainActor
struct CodexSourceQuestionTurnTests {

    @MainActor
    private final class Recorder {
        let source = CodexSource()
        var events: [AgentEvent] = []
        var interactions: [ConnectorInteraction] = []

        init() {
            source.onEvent = { [weak self] event in self?.events.append(event) }
            source.onInteraction = { [weak self] interaction in self?.interactions.append(interaction) }
        }

        func settle() async {
            for _ in 0..<20 { await Task.yield() }
        }
    }

    private func questionStop(sessionId: String, taskId: String?) -> AgentEvent {
        AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: sessionId,
            cwd: "/Users/test/project",
            source: "codex-cli",
            lastAssistantMessage: "The form is ready.\n\nShould I submit again?",
            taskId: taskId
        )
    }

    @Test func hookStopEndingOnAQuestionIsForwardedThenPresentsTheQuestion() async throws {
        let recorder = Recorder()
        let sessionId = "codex-\(UUID().uuidString)"

        recorder.source.handleHookEvent(questionStop(sessionId: sessionId, taskId: "turn-1"))
        await recorder.settle()

        #expect(recorder.events.map(\.eventType) == [.stop], "the session must go idle")
        let interaction = try #require(recorder.interactions.first)
        #expect(recorder.interactions.count == 1)
        #expect(interaction.request.toolName == "AskUserQuestion")
        #expect(interaction.request.message == "Should I submit again?")
        #expect(interaction.request.toolUseId == "codex-turn-question-\(sessionId)-turn-1")
        #expect(interaction.transport.capabilities == [.openTerminal], "the user answers in Codex")
    }

    @Test func sessionLogStopForTheSameQuestionDoesNotReopenOrCloseTheCard() async {
        let recorder = Recorder()
        let sessionId = "codex-\(UUID().uuidString)"

        // The hook Stop may lack a turn id while the log carries one, so
        // task-key dedup cannot match them; the question itself does.
        recorder.source.handleHookEvent(questionStop(sessionId: sessionId, taskId: nil))
        recorder.source.routeFromJSONL(questionStop(sessionId: sessionId, taskId: "turn-1"))
        await recorder.settle()

        #expect(recorder.events.count == 1, "a second Stop would dismiss the open card")
        #expect(recorder.interactions.count == 1)
    }

    @Test func sameQuestionInTheNextTurnIsPresentedAgain() async {
        let recorder = Recorder()
        let sessionId = "codex-\(UUID().uuidString)"

        recorder.source.handleHookEvent(questionStop(sessionId: sessionId, taskId: "turn-1"))
        recorder.source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.userPromptSubmit.rawValue,
            sessionId: sessionId,
            source: "codex-cli",
            taskId: "turn-2"
        ))
        recorder.source.handleHookEvent(questionStop(sessionId: sessionId, taskId: "turn-2"))
        await recorder.settle()

        #expect(recorder.interactions.count == 2)
    }

    @Test func completedStopPresentsNoQuestion() async {
        let recorder = Recorder()
        recorder.source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.stop.rawValue,
            sessionId: "codex-\(UUID().uuidString)",
            source: "codex-cli",
            lastAssistantMessage: "Committed the change.",
            taskId: "turn-1"
        ))
        await recorder.settle()

        #expect(recorder.events.map(\.eventType) == [.stop])
        #expect(recorder.interactions.isEmpty)
    }

    @Test func asyncQuestionReceiptFromHooksIsNotForwarded() {
        let recorder = Recorder()
        let sessionId = "codex-\(UUID().uuidString)"

        recorder.source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.postToolUse.rawValue,
            sessionId: sessionId,
            toolName: CodexEventMapper.asyncQuestionToolName,
            toolUseId: "call_async_q",
            source: "codex-cli"
        ))
        recorder.source.handleHookEvent(AgentEvent(
            hookEventName: HookEventType.postToolUse.rawValue,
            sessionId: sessionId,
            toolName: "exec_command",
            toolUseId: "call_exec",
            source: "codex-cli"
        ))

        #expect(recorder.events.map(\.toolUseId) == ["call_exec"])
    }
}
