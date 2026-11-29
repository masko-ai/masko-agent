import Foundation
import Testing
@testable import masko

/// Replays real Codex Desktop turns from session logs through the same path
/// the app uses when hooks are not installed:
///
/// ```
/// fixture JSONL line → CodexEventMapper → CodexSource.routeFromJSONL
///   → the Codex AgentSystemApp (sessions, cards, toasts) → mascot timeline
/// ```
///
/// Fixtures are sanitized captures under `Tests/Fixtures/codex-desktop/`:
/// - `v0.162.0-alpha.17.2/completed-turn.jsonl`: a plain turn.
/// - `v0.162.0-alpha.17.2/async-question-turn.jsonl`: Codex asks with
///   `request_user_input_async`, keeps working, and the user answers.
/// - `v0.160.0/question-turn.jsonl`: an async question mid-turn, then a
///   final answer that ends on a question.
///
/// Canvas: `Tests/Fixtures/mascots/otto/canvas.json`
/// (idle → watching on `behavior::working` → alert on `behavior::attention`).
@MainActor
struct CodexDesktopReplayTests {

    @MainActor
    private final class Replay {
        let harness = E2EHarness()
        let timeline: MascotTimeline
        let source = CodexSource()
        let fileURL: URL
        let lines: [String]
        private(set) var emitted: [AgentEvent] = []
        private var context: CodexSessionContext?
        private var nextIndex = 0

        init(fixture: String) throws {
            timeline = try MascotTimeline(harness: harness, canvasFixture: "mascots/otto/canvas.json")
            fileURL = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .appendingPathComponent("Fixtures/codex-desktop/\(fixture)")
            lines = try String(contentsOf: fileURL, encoding: .utf8)
                .components(separatedBy: "\n")
                .filter { !$0.isEmpty }
            harness.attach(source)
            let deliver = source.onEvent
            source.onEvent = { [weak self] event in
                self?.emitted.append(event)
                deliver?(event)
            }
        }

        func index(where predicate: (String) -> Bool) throws -> Int {
            let found = lines.firstIndex(where: predicate)
            return try #require(found)
        }

        /// Replays lines up to and including `index`. Interactions start in
        /// tasks, as they do live, so each line gets a few cooperative turns
        /// before the next one, matching the seconds between real records.
        func replay(through index: Int) async {
            while nextIndex <= index, nextIndex < lines.count {
                let result = CodexEventMapper.parse(line: lines[nextIndex], fileURL: fileURL, context: context)
                if let updated = result.context {
                    context = context?.merged(with: updated) ?? updated
                }
                for event in result.events {
                    source.routeFromJSONL(event)
                }
                nextIndex += 1
                for _ in 0..<50 { await Task.yield() }
            }
        }

        func replayAll() async {
            await replay(through: lines.count - 1)
        }

        func count(_ type: HookEventType) -> Int {
            emitted.filter { $0.eventType == type }.count
        }

        var questionCards: [NotificationMessage] {
            harness.notifications.pending.filter { $0.category == .elicitationDialog }
        }

        var completionToasts: [NotificationMessage] {
            harness.notifications.orderedToasts
                .map(\.notification)
                .filter { $0.category == .taskCompleted }
        }
    }

    @Test func completedTurnEmitsOneTaskCompletedAndOneCompletionToast() async throws {
        let replay = try Replay(fixture: "v0.162.0-alpha.17.2/completed-turn.jsonl")
        defer { replay.harness.shutdown() }

        let started = try replay.index { $0.contains(#""type":"task_started""#) }
        await replay.replay(through: started)
        #expect(replay.timeline.currentNodeId == "watching", "a started turn shows the working mascot")

        await replay.replayAll()

        #expect(replay.count(.taskCompleted) == 1, "one turn completes once, whatever its item count")
        #expect(replay.count(.stop) == 1)
        #expect(replay.completionToasts.count == 1)
        #expect(replay.questionCards.isEmpty)
        #expect(!replay.harness.hasRunningAgentSession)
        #expect(replay.timeline.currentNodeId != "watching", "the mascot leaves working when the turn ends")
    }

    @Test func asyncQuestionCardStaysOpenUntilTheUserAnswers() async throws {
        let replay = try Replay(fixture: "v0.162.0-alpha.17.2/async-question-turn.jsonl")
        defer { replay.harness.shutdown() }

        let ask = try replay.index { $0.contains(#""name":"request_user_input_async""#) }
        let receipt = try replay.index { $0.contains(#"{\"accepted\":true}"#) }
        let answer = try replay.index {
            $0.contains(#""type":"response_item""#) && $0.contains("send_user_message_question_reply")
        }

        await replay.replay(through: ask)
        let card = try #require(replay.questionCards.first)
        #expect(replay.questionCards.count == 1)
        #expect(card.body == "Which browser are you signed in to the calendar with: Safari, another Chrome profile, or another browser?")
        #expect(replay.harness.agentNeedsAttention)
        #expect(replay.timeline.currentNodeId == "alert")

        await replay.replay(through: receipt)
        #expect(replay.questionCards.count == 1, "the delivery receipt is not an answer")

        await replay.replay(through: answer)
        #expect(replay.questionCards.isEmpty, "answering in Codex closes the card")

        await replay.replayAll()
        #expect(replay.count(.taskCompleted) == 1)
        #expect(replay.completionToasts.count == 1)
        #expect(!replay.harness.hasRunningAgentSession)
    }

    @Test func turnEndingOnAQuestionShowsTheQuestionInsteadOfACompletion() async throws {
        let replay = try Replay(fixture: "v0.160.0/question-turn.jsonl")
        defer { replay.harness.shutdown() }

        await replay.replayAll()

        let card = try #require(replay.questionCards.first)
        #expect(replay.questionCards.count == 1, "the turn-end question replaces the earlier mid-turn card")
        #expect(card.body == "There is also a table booked for **Friday**. Should I **book again**, or **follow up on the existing booking**?")
        #expect(replay.count(.stop) == 1)
        #expect(replay.count(.taskCompleted) == 0)
        #expect(replay.completionToasts.isEmpty, "a question is not a completed task")
        #expect(!replay.harness.hasRunningAgentSession, "the turn is over")
        #expect(replay.harness.agentNeedsAttention)
        #expect(replay.timeline.currentNodeId == "alert")
    }
}
