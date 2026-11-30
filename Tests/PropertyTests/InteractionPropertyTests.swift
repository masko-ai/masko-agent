import Foundation
import XCTest
@testable import masko

/// Rules of permission and question cards: matching ids, dismissals and
/// what a card shows, checked on generated bursts and interleavings.
@MainActor
final class InteractionPropertyTests: PropertySuite {
    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!

    override func setUp() async throws {
        sandbox = TestSandbox()
        notifications = NotificationStore(storageDirectory: sandbox.directory)
    }

    override func tearDown() async throws {
        notifications.stopTimers()
        notifications = nil
        sandbox.cleanup()
    }

    private func request(session: String, toolName: String = "Bash", command: String?, toolUseId: String?) -> InteractionRequest {
        InteractionRequest(
            id: UUID(), sessionId: session, toolName: toolName,
            toolInput: command.map { ["command": AnyCodable($0)] }, toolUseId: toolUseId, assistantDisplayName: "Codex"
        )
    }

    private func insert(_ registry: ActiveInteractionRegistry, _ request: InteractionRequest, resolved: String?) {
        let transport = MockResponseTransport()
        registry.insert(
            id: request.id, request: request, transport: transport, resolvedToolUseId: resolved,
            responseHandler: TestInteractionResponseHandler(transport: transport)
        )
    }

    // CODEX-01 (masko-desktop Codex burst history): a burst of approvals collided on one cache key.
    func testEveryCardOfABurstRecoversItsOwnToolUseIdAndClears() {
        forAll(generate: { g -> (commands: [String], cacheOrder: [Int], requestOrder: [Int], doneOrder: [Int]) in
            let commands = Array(Set(g.array(1...8) { g in g.pick(["ls", "npm test", "git status", "make"]) + " " + g.identifier() }))
            let indices = Array(commands.indices)
            return (commands, g.shuffled(indices), g.shuffled(indices), g.shuffled(indices))
        }) { input in
            let registry = ActiveInteractionRegistry()
            let session = "burst-\(UUID().uuidString)"
            let ids = input.commands.map { _ in "call-\(UUID().uuidString.prefix(8))" }
            for index in input.cacheOrder {
                registry.cachePreToolUse(sessionId: session, agentId: nil, toolName: "Bash", toolUseId: ids[index], command: input.commands[index])
            }
            for index in input.requestOrder {
                let card = self.request(session: session, command: input.commands[index], toolUseId: nil)
                let recovered = registry.takeCachedToolUseId(for: card)
                try expectEqual(recovered, ids[index], "card for \(input.commands[index])")
                self.insert(registry, card, resolved: recovered)
            }
            for index in input.doneOrder {
                if let match = registry.firstMatchingID(sessionId: session, toolUseId: ids[index]) {
                    registry.removeRuntimeState(for: match.id)
                }
            }
            try expectEqual(registry.requestCount, 0, "cards left after every PostToolUse")
        }
    }

    // CODEX-02 (masko-desktop Codex async-insert history): a dismiss before the card's insert orphaned the card.
    func testTombstonesSuppressExactlyOneInsertWithinTheirTTLAndSession() {
        enum Step { case resolve(session: Int, id: Int), add(session: Int, id: Int), wait(Double) }
        forAll(runs: 300, generate: { g in
            g.array(1...14) { g -> Step in
                switch g.int(0..<5) {
                case 0, 1: return .resolve(session: g.int(0...1), id: g.int(0...2))
                case 2, 3: return .add(session: g.int(0...1), id: g.int(0...2))
                default: return .wait(g.pick([0.5, 1.5, 2.9, 3.5]))
                }
            }
        }) { steps in
            let registry = ActiveInteractionRegistry()
            var now = Date(timeIntervalSince1970: 1_000_000)
            var modelCards: [String: Int] = [:]
            var modelTombstones: [String: Date] = [:]
            for step in steps {
                switch step {
                case let .wait(seconds):
                    now = now.addingTimeInterval(seconds)
                case let .resolve(session, id):
                    let key = "s\(session)|t\(id)"
                    if let match = registry.firstMatchingID(sessionId: "s\(session)", toolUseId: "t\(id)") {
                        registry.removeRuntimeState(for: match.id)
                    } else {
                        registry.recordResolvedToolUseTombstone(sessionId: "s\(session)", toolUseId: "t\(id)", at: now)
                    }
                    if (modelCards[key] ?? 0) > 0 {
                        modelCards[key]! -= 1
                    } else {
                        modelTombstones = modelTombstones.filter { now.timeIntervalSince($0.value) <= 3 }
                        modelTombstones[key] = now
                    }
                case let .add(session, id):
                    let key = "s\(session)|t\(id)"
                    let dropped = registry.consumeResolvedToolUseTombstone(sessionId: "s\(session)", toolUseId: "t\(id)", now: now)
                    if !dropped {
                        self.insert(registry, self.request(session: "s\(session)", command: nil, toolUseId: "t\(id)"), resolved: "t\(id)")
                    }
                    let stamp = modelTombstones.removeValue(forKey: key)
                    let modelDrops = stamp.map { now.timeIntervalSince($0) <= 3 } ?? false
                    try expectEqual(dropped, modelDrops, "drop of \(key) after \(steps)")
                    if !modelDrops { modelCards[key, default: 0] += 1 }
                }
            }
            try expectEqual(registry.requestCount, modelCards.values.reduce(0, +), "cards on screen")
        }
    }

    // CODEX-16 (masko-desktop d010902, 01d39fd, 9d39b8f, v0.13.2): question cards were closed by the wrong events.
    func testCodexEventsDismissExactlyTheirOwnCard() async throws {
        let app = AgentSystemApp(spec: .codex)
        let lifecycle = notifications.controlInteractionLifecycle
        let context = AppRuntimeContext(
            mascot: AppRuntimeMascotControl(publish: { _ in }, placeMascot: { _, _ in }, supportsInput: { _ in true }).context(for: "codex"),
            interactions: .noop,
            haptics: .noop,
            agent: AgentContext(
                sessions: .noop, tokens: .noop,
                permissions: AgentPermissionsContext(
                    cache: { lifecycle.cachePreToolUse(sessionId: $0, agentId: $1, toolName: $2, toolUseId: $3, command: $4) },
                    dismissByToolUseId: { lifecycle.dismissByToolUseId(sessionId: $0, toolUseId: $1) },
                    dismissForAgent: { lifecycle.dismissForAgent(sessionId: $0, agentId: $1) },
                    hasActivePermissionRequest: { lifecycle.hasActiveInteraction(sessionId: $0) },
                    dismissToastsForSession: { _ in }
                ),
                lifecycle: .noop
            )
        )
        let source = CodexSource()
        source.onEvent = { app.handle(event: $0, context: context) }
        await forAllAsync(runs: 60, generate: { g in
            (cards: g.array(1...4) { g in g.identifier() }, other: g.identifier(), target: g.int(0...3), receipt: g.bool())
        }) { input in
            let session = "dismiss-\(UUID().uuidString)"
            let ids = Array(Set(input.cards)).map { "call-\($0)" }
            for id in ids {
                let event = AgentEvent(
                    hookEventName: "PermissionRequest", sessionId: session, toolName: "AskUserQuestion",
                    toolInput: ["questions": AnyCodable([["question": "Pick for \(id)?", "options": []]])], toolUseId: id, source: "codex-cli"
                )
                let added = self.notifications.controlInteractionChannel.add(event: event, transport: MockResponseTransport())
                try expect(added != nil, "card \(id) was not added")
            }
            let target = ids[input.target % ids.count]
            // The async question tool's delivery receipt is not an answer.
            source.handleHookEvent(AgentEvent(
                hookEventName: "PostToolUse", sessionId: session, toolName: CodexEventMapper.asyncQuestionToolName,
                toolUseId: target, source: "codex-cli"
            ))
            for id in ids {
                try expect(self.notifications.firstActiveInteractionID(sessionId: session, toolUseId: id) != nil, "a receipt closed \(id)")
            }
            // Any other tool result closes exactly its own card.
            source.handleHookEvent(AgentEvent(
                hookEventName: input.receipt ? "PostToolUseFailure" : "PostToolUse", sessionId: session,
                toolName: "exec_command", toolUseId: target, source: "codex-cli"
            ))
            for id in ids {
                let open = self.notifications.firstActiveInteractionID(sessionId: session, toolUseId: id) != nil
                try expectEqual(open, id != target, "card \(id) after the result of \(target)")
            }
            // A turn that ends on a question keeps the question card it opens.
            var presented: [ConnectorInteraction] = []
            source.onInteraction = { presented.append($0) }
            source.handleHookEvent(AgentEvent(
                hookEventName: "Stop", sessionId: session, source: "codex-cli",
                lastAssistantMessage: "Done.\n\nShould I deploy \(input.other)?", taskId: "turn-\(input.other)"
            ))
            for _ in 0..<20 { await Task.yield() }
            try expectEqual(presented.count, 1, "question cards for a turn-end question")
            try expectEqual(presented.first?.request.message, "Should I deploy \(input.other)?", "question text")
        }
    }

    // CODEX-16 (masko-desktop d010902, v0.13.2): a Codex Stop closed a pending async question card (fixed).
    func testCodexStopKeepsAPendingAskUserQuestionCard() {
        let lifecycle = notifications.controlInteractionLifecycle
        let session = "stop-\(UUID().uuidString)"
        let question = AgentEvent(
            hookEventName: "PermissionRequest", sessionId: session, toolName: "AskUserQuestion",
            toolInput: ["questions": AnyCodable([["question": "Pick?", "options": []]])], toolUseId: "call-q", source: "codex-cli"
        )
        _ = notifications.controlInteractionChannel.add(event: question, transport: MockResponseTransport())
        let permission = AgentEvent(
            hookEventName: "PermissionRequest", sessionId: session, toolName: "Bash",
            toolInput: ["command": AnyCodable("ls")], toolUseId: "call-p", source: "codex-cli"
        )
        _ = notifications.controlInteractionChannel.add(event: permission, transport: MockResponseTransport())
        XCTAssertTrue(AgentAppSpec.codex.permissions?.dismissAllOn.contains(.stop) == true)
        // The Codex app on a Stop, with the production permission wiring.
        let app = AgentSystemApp(spec: .codex)
        let context = AppRuntimeContext(
            mascot: AppRuntimeMascotControl(publish: { _ in }, placeMascot: { _, _ in }, supportsInput: { _ in true }).context(for: "codex"),
            interactions: .noop,
            haptics: .noop,
            agent: AgentContext(
                sessions: .noop, tokens: .noop,
                permissions: AgentPermissionsContext(
                    cache: { lifecycle.cachePreToolUse(sessionId: $0, agentId: $1, toolName: $2, toolUseId: $3, command: $4) },
                    dismissByToolUseId: { lifecycle.dismissByToolUseId(sessionId: $0, toolUseId: $1) },
                    dismissForAgent: { lifecycle.dismissForAgent(sessionId: $0, agentId: $1) },
                    hasActivePermissionRequest: { lifecycle.hasActiveInteraction(sessionId: $0) },
                    dismissToastsForSession: { _ in },
                    dismissOpenByToolUseId: { lifecycle.dismissOpenByToolUseId(sessionId: $0, toolUseId: $1) },
                    dismissForAgentKeepingQuestions: { lifecycle.dismissForAgent(sessionId: $0, agentId: $1, keepingQuestions: true) }
                ),
                lifecycle: .noop
            )
        )
        app.handle(event: AgentEvent(hookEventName: "Stop", sessionId: session, source: "codex-cli"), context: context)
        XCTAssertNotNil(notifications.firstActiveInteractionID(sessionId: session, toolUseId: "call-q"), "a Stop closed the question")
        XCTAssertNil(notifications.firstActiveInteractionID(sessionId: session, toolUseId: "call-p"), "a Stop kept a permission card")
        // The answer arrives as UserPromptSubmit and closes the question.
        app.handle(event: AgentEvent(hookEventName: "UserPromptSubmit", sessionId: session, source: "codex-cli"), context: context)
        XCTAssertNil(notifications.firstActiveInteractionID(sessionId: session, toolUseId: "call-q"), "the answer kept the question")
    }

    // CODEX-17 (masko-desktop Codex card history): permission cards showed a generic text instead of `cmd`.
    nonisolated func testCardPreviewShowsTheCommandAndIsCutAtTheLimit() {
        forAll(runs: 300, generate: { g in
            (command: g.bool(0.2) ? String(repeating: g.identifier() + " ", count: g.int(20...60)) : g.nastyString(1...40),
             key: g.pick(["cmd", "command"]), arrayCommand: g.bool(0.4))
        }) { input in
            var toolInput: [String: AnyCodable] = [input.key: AnyCodable(input.command)]
            if input.key == "cmd", input.arrayCommand { toolInput["command"] = AnyCodable(["/bin/zsh", "-lc", "x"]) }
            let request = InteractionRequest(id: UUID(), toolName: "exec_command", toolInput: toolInput, assistantDisplayName: "Codex")
            let clean = input.command.replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            let expected = clean.count > 200 ? String(clean.prefix(200)) + "..." : clean
            try expectEqual(request.toolInputPreview, expected, "preview")
            try expect(request.toolInputPreview.count <= 203, "preview longer than the limit")
            try expectEqual(request.fullToolInputText, input.command.trimmingCharacters(in: .whitespaces), "full text")
        }
    }

    // CODEX-07 (masko-desktop Codex question history): Codex Desktop question shapes were not recognized.
    nonisolated func testBothCodexQuestionShapesKeepEveryQuestionAndOptionInOrder() {
        let file = URL(fileURLWithPath: "/tmp/rollout-2026-01-01T00-00-00-0a0b0c0d-0000-4000-8000-000000000001.jsonl")
        forAll(generate: { g in
            (async: g.bool(), questions: g.array(1...4) { g in (text: g.nastyString(1...20), options: g.array(0...4) { g in g.nastyString(1...10) }) })
        }) { input in
            let questions: [[String: Any]] = input.questions.map { question in
                input.async
                    ? ["title": question.text, "options": question.options]
                    : ["question": question.text, "options": question.options.map { ["label": $0, "description": "d"] }]
            }
            let arguments = String(data: try JSONSerialization.data(withJSONObject: ["questions": questions]), encoding: .utf8)!
            let record: [String: Any] = ["type": "response_item", "payload": [
                "type": "function_call", "name": input.async ? CodexEventMapper.asyncQuestionToolName : "request_user_input",
                "call_id": "call-1", "arguments": arguments
            ]]
            let line = String(data: try JSONSerialization.data(withJSONObject: record), encoding: .utf8)!
            let events = CodexEventMapper.parse(line: line, fileURL: file, context: nil).events
            guard let ask = events.first(where: { $0.toolName == "AskUserQuestion" }) else {
                throw PropertyFailure(message: "no question card")
            }
            let parsed = InteractionRequest(agentEvent: ask).parsedQuestions ?? []
            let blank = input.questions.contains { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if blank { return }
            try expectEqual(parsed.map(\.question), input.questions.map { input.async ? $0.text.trimmed : $0.text }, "questions")
            for (question, expected) in zip(parsed, input.questions) {
                let labels = expected.options.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                try expectEqual(question.options.map(\.label), input.async ? labels.map(\.trimmed) : expected.options, "options")
            }
        }
    }

    // CLAUDE-14 (masko-desktop plan card history): the plan came from the wrong project or was cut.
    nonisolated func testPlanTextInTheInputWinsAndForeignTranscriptsReadNothing() {
        let home = NSHomeDirectory()
        forAll(generate: { g in
            (plan: g.optional(0.5) { g in g.nastyString(1...30) }, key: g.pick(["plan", "planContent"]),
             transcript: g.pick([
                home + "/.claude/projects/" + g.identifier() + "/" + g.identifier() + ".jsonl",
                home + "/.claude/projects/../../" + g.identifier() + "/x.jsonl",
                home + "/.claude-other/projects/" + g.identifier() + "/x.jsonl",
                g.path() + "/projects/x.jsonl",
                g.identifier() + "/relative.jsonl",
             ]))
        }) { input in
            var toolInput: [String: AnyCodable] = [:]
            if let plan = input.plan { toolInput[input.key] = AnyCodable(plan) }
            let request = InteractionRequest(
                id: UUID(), toolName: "ExitPlanMode", toolInput: toolInput, transcriptPath: input.transcript, assistantDisplayName: "Claude Code"
            )
            if let plan = input.plan, !plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try expectEqual(request.planFileContent, plan.trimmingCharacters(in: .whitespacesAndNewlines), "plan text")
            }
            let normalized = URL(fileURLWithPath: input.transcript).standardizedFileURL.path
            let inside = input.transcript.hasPrefix("/") && normalized.hasPrefix(home + "/.claude/projects/")
            if !inside, ClaudeAccountRegistry.extraAccounts.isEmpty {
                try expect(request.claudeConfigRoot == nil, "a foreign transcript named a config root: \(input.transcript)")
            }
            if inside { try expectEqual(request.claudeConfigRoot, home + "/.claude", "default account root") }
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
