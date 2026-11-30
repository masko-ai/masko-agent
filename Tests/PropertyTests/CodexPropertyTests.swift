import Foundation
import XCTest
@testable import masko

/// Rules of the Codex integration: the session-log mapper, the hook and log
/// paths of ``CodexSource`` and the session monitor, checked on generated
/// records, event orders and file histories.
@MainActor
final class CodexPropertyTests: PropertySuite {
    nonisolated private static let file = URL(fileURLWithPath: "/tmp/rollout-2026-01-01T00-00-00-0a0b0c0d-0000-4000-8000-000000000001.jsonl")
    nonisolated private static let fileSession = "0a0b0c0d-0000-4000-8000-000000000001"

    nonisolated private static func line(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    nonisolated private static func parse(_ object: [String: Any], context: CodexSessionContext? = nil) -> CodexParseResult {
        CodexEventMapper.parse(line: line(object), fileURL: file, context: context)
    }

    @MainActor
    private final class Recorder {
        let source = CodexSource()
        var events: [AgentEvent] = []
        var interactions: [ConnectorInteraction] = []

        init() {
            source.onEvent = { [weak self] in self?.events.append($0) }
            source.onInteraction = { [weak self] in self?.interactions.append($0) }
        }

        func settle() async {
            for _ in 0..<20 { await Task.yield() }
        }
    }

    // MARK: - Mapper

    // CODEX-03 (masko-desktop Codex question history): a synthesized question had no stable id.
    nonisolated func testSynthesizedQuestionIdsAreStableAndDistinct() {
        forAll(generate: { g in
            (message: g.nastyString(1...20) + "?", stamps: (g.int(0...1_000_000), g.int(0...1_000_000)))
        }) { input in
            func record(_ stamp: Int) -> [String: Any] {
                ["type": "event_msg", "timestamp": "2026-01-01T00:00:\(stamp)Z",
                 "payload": ["type": "agent_message", "message": input.message, "phase": "commentary"]]
            }
            func questionId(_ stamp: Int, session: String? = nil) -> String? {
                let context = session.map { CodexSessionContext(sessionId: $0, cwd: nil, source: nil, originator: nil) }
                return Self.parse(record(stamp), context: context).events.first { $0.eventType == .permissionRequest }?.toolUseId
            }
            guard input.message.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") else { return }
            let first = try XCTUnwrap(questionId(input.stamps.0))
            try expectEqual(questionId(input.stamps.0), first, "same record, other id")
            if input.stamps.0 != input.stamps.1 {
                try expect(questionId(input.stamps.1) != first, "two records share an id")
            }
            try expect(questionId(input.stamps.0, session: "other-session") != first, "two sessions share an id")
        }
    }

    // CODEX-06 (masko-desktop Codex Desktop history): one Task completed per item instead of per turn.
    nonisolated func testOneTurnCompletionPerTaskCompleteRecord() {
        let kinds = ["task_started", "task_complete", "item_completed", "agent_message", "token_count", "user_message", "agent_reasoning"]
        forAll(generate: { g in g.array(0...30) { g in (g.pick(kinds), g.nastyString(1...12)) } }) { records in
            var context: CodexSessionContext?
            var completions = 0
            for (index, (kind, text)) in records.enumerated() {
                let result = Self.parse(["type": "event_msg", "payload": [
                    "type": kind, "turn_id": "turn-\(index)", "message": text, "text": text, "last_agent_message": text
                ]], context: context)
                context = result.context ?? context
                completions += result.events.filter { $0.eventType == .stop && $0.reason == "completed" }.count
            }
            try expectEqual(completions, records.filter { $0.0 == "task_complete" }.count, "turn completions")
        }
    }

    // CODEX-13 (masko-desktop Codex mapper history): outputs lost their tool name; message items doubled notifications.
    nonisolated func testOutputsCarryTheirCallsToolNameAndMessageItemsAreSilent() {
        forAll(generate: { g in
            (calls: g.array(1...6) { g in (id: "call-\(g.identifier())", name: g.pick(["exec_command", "apply_patch", "web_fetch", g.identifier()])) },
             outputs: g.int(0...100), messages: g.array(0...4) { g in (g.pick(["user", "assistant"]), g.pick(["commentary", "final_answer"]), g.nastyString(1...20)) })
        }) { input in
            var context: CodexSessionContext?
            var names: [String: String] = [:]
            for call in input.calls {
                names[call.id] = call.name
                let result = Self.parse(["type": "response_item", "payload": [
                    "type": "function_call", "name": call.name, "call_id": call.id, "arguments": "{}"
                ]], context: context)
                context = result.context ?? context
            }
            var g = Gen(seed: UInt64(input.outputs))
            for call in g.shuffled(input.calls) {
                let result = Self.parse(["type": "response_item", "payload": [
                    "type": g.pick(["function_call_output", "custom_tool_call_output"]), "call_id": call.id, "output": "done"
                ]], context: context)
                context = result.context ?? context
                try expectEqual(result.events.first?.toolName, names[call.id], "tool name of \(call.id)")
            }
            for (role, phase, text) in input.messages {
                let result = Self.parse(["type": "response_item", "payload": [
                    "type": "message", "role": role, "phase": phase, "content": [["type": "output_text", "text": text]]
                ]], context: context)
                try expect(result.events.isEmpty, "\(role) \(phase) message produced \(result.events.map(\.hookEventName))")
            }
        }
    }

    // CODEX-14 (masko-desktop Codex mapper history): failed tools without a status field showed as successes.
    nonisolated func testToolFailureFollowsExitCodesAndErrorsWhereverTheyAre() {
        forAll(runs: 400, generate: { g in
            (exit: g.pick([nil, 0, 0, 1, 2, 127, -1]), place: g.int(0..<5), error: g.pick([nil, "", "boom", "  "]),
             errorPlace: g.int(0..<3), status: g.pick([nil, "completed", "ok"]), useInput: g.bool(), args: g.identifier())
        }) { input in
            var payload: [String: Any] = ["type": "function_call_output", "call_id": "c1", "name": "exec_command"]
            var output: [String: Any] = [:]
            var text: String?
            if let exit = input.exit {
                switch input.place {
                case 0: payload["exit_code"] = exit
                case 1: output["exit_code"] = exit
                case 2: output["metadata"] = ["exit_code": exit]
                case 3: output["exit_code"] = "\(exit)"
                default: text = "Process ran.\nExit code: \(exit)\nOutput: x"
                }
            }
            if let error = input.error {
                // A text output carries no object, so its error sits on the record.
                switch text == nil ? input.errorPlace : 0 {
                case 0: payload["error"] = error
                case 1: output["error"] = error
                default: output["metadata"] = (output["metadata"] as? [String: Any] ?? [:]).merging(["error": error]) { a, _ in a }
                }
            }
            if let status = input.status { payload["status"] = status }
            if let text {
                payload["output"] = text
            } else if !output.isEmpty {
                payload["output"] = Self.line(output)
            }
            let event = try XCTUnwrap(Self.parse(["type": "response_item", "payload": payload]).events.first)
            let nonZeroExit = (input.exit ?? 0) != 0
            let hasError = (input.error?.trimmingCharacters(in: .whitespaces).isEmpty == false)
            try expectEqual(event.eventType, nonZeroExit || hasError ? .postToolUseFailure : .postToolUse, "for \(payload)")

            let arguments = Self.line(["cmd": input.args])
            let key = input.useInput ? "input" : "arguments"
            let call = Self.parse(["type": "response_item", "payload": [
                "type": g_type(input.useInput), "name": "shell", "call_id": "c2", key: arguments
            ]]).events.first
            try expectEqual(call?.toolInput?["cmd"]?.value as? String, input.args, "tool input from \(key)")
        }
    }

    nonisolated private func g_type(_ custom: Bool) -> String { custom ? "custom_tool_call" : "function_call" }

    // CODEX-15 (masko-desktop Codex token history): token_count without rate limits gave nothing.
    func testTokenUsageIsReadWithOrWithoutRateLimitsAndRecordedOnce() {
        forAll(generate: { g in
            (input: g.int(0...2_000_000), output: g.int(0...500_000), cached: g.int(0...1_000_000),
             rateLimits: g.bool(), asString: g.bool(0.2), events: g.array(0...12) { g in g.pick(["token", "Stop", "PreToolUse", "Notification", "PostToolUse"]) })
        }) { input in
            var usage: [String: Any] = ["input_tokens": input.input, "output_tokens": input.output, "cached_input_tokens": input.cached]
            if input.asString { usage = usage.mapValues { "\($0)" } }
            var payload: [String: Any] = ["type": "token_count", "info": ["total_token_usage": usage]]
            if input.rateLimits { payload["rate_limits"] = ["primary": ["used_percent": 3.0]] }
            let event = try XCTUnwrap(Self.parse(["type": "event_msg", "payload": payload]).events.first)
            try expectEqual(event.inputTokens, input.input, "input tokens")
            try expectEqual(event.outputTokens, input.output, "output tokens")
            try expectEqual(event.cacheReadInputTokens, input.cached, "cached tokens")

            var recorded = 0
            let app = AgentSystemApp(spec: .codex)
            let context = AppRuntimeContext(
                mascot: AppRuntimeMascotControl(publish: { _ in }, placeMascot: { _, _ in }, supportsInput: { _ in true }).context(for: "codex"),
                interactions: .noop, haptics: .noop,
                agent: AgentContext(sessions: .noop, tokens: AgentTokensContext(record: { _ in recorded += 1 }), permissions: .noop, lifecycle: .noop)
            )
            var expected = 0
            for name in input.events {
                let sent = name == "token" ? event : AgentEvent(hookEventName: name, sessionId: "s", source: "codex-cli")
                if name == "token" || name == "Stop" { expected += 1 }
                app.handle(event: sent, context: context)
            }
            try expectEqual(recorded, expected, "ledger records for \(input.events)")
        }
    }

    // MARK: - CodexSource

    // CODEX-04 (masko-desktop 6d4fb13, 208bddb): a turn ending on a question was silent or showed Task completed.
    func testATurnEndingOnAQuestionGoesIdleAndOpensOneCardPerTurn() async {
        await forAllAsync(generate: { g in
            (question: "Should I " + g.identifier() + "?", logFirst: g.bool(), hookTask: g.bool(), nextTurn: g.bool(), prefix: g.optional { $0.nastyString(1...20) })
        }) { input in
            let recorder = Recorder()
            let session = "codex-q-\(UUID().uuidString)"
            let text = (input.prefix.map { $0 + "\n\n" } ?? "") + input.question
            func stop(_ task: String?) -> AgentEvent {
                AgentEvent(hookEventName: "Stop", sessionId: session, source: "codex-cli", lastAssistantMessage: text, taskId: task)
            }
            let hook = stop(input.hookTask ? "turn-1" : nil)
            let log = stop("turn-1")
            try expect(AgentAppSpec.codex.skipsLifecycleToast(hook), "a completion toast for a question turn")
            if input.logFirst {
                recorder.source.routeFromJSONL(log)
                recorder.source.handleHookEvent(hook)
            } else {
                recorder.source.handleHookEvent(hook)
                recorder.source.routeFromJSONL(log)
            }
            await recorder.settle()
            try expectEqual(recorder.events.filter { $0.eventType == .stop }.count, 1, "Stops forwarded")
            try expectEqual(recorder.interactions.count, 1, "question cards")
            try expectEqual(recorder.interactions.first?.request.message, input.question, "card text")
            if input.nextTurn {
                recorder.source.handleHookEvent(AgentEvent(hookEventName: "UserPromptSubmit", sessionId: session, source: "codex-cli", taskId: "turn-2"))
                recorder.source.handleHookEvent(stop("turn-2"))
                await recorder.settle()
                try expectEqual(recorder.interactions.count, 2, "the next turn's question")
            }
        }
    }

    // CODEX-05 (masko-desktop Codex Desktop history): an async question's receipt closed its card.
    func testAsyncQuestionReceiptsAreNeverForwarded() async {
        await forAllAsync(generate: { g in (failure: g.bool(), id: g.identifier(), output: g.pick(["{\"accepted\":true}", "ok", ""])) }) { input in
            let recorder = Recorder()
            let session = "codex-r-\(UUID().uuidString)"
            recorder.source.handleHookEvent(AgentEvent(
                hookEventName: input.failure ? "PostToolUseFailure" : "PostToolUse", sessionId: session,
                toolName: CodexEventMapper.asyncQuestionToolName, toolUseId: input.id, source: "codex-cli"
            ))
            var context = Self.parse(["type": "response_item", "payload": [
                "type": "function_call", "name": CodexEventMapper.asyncQuestionToolName, "call_id": input.id,
                "arguments": Self.line(["questions": [["title": "Pick?", "options": ["a"]]]])
            ]]).context
            let receipt = Self.parse(["type": "response_item", "payload": [
                "type": "function_call_output", "call_id": input.id, "output": input.output
            ]], context: context)
            context = receipt.context ?? context
            // The session log alone, with no hook to deduplicate against.
            let logOnly = Recorder()
            receipt.events.forEach(logOnly.source.routeFromJSONL)
            await recorder.settle()
            await logOnly.settle()
            try expect(recorder.events.isEmpty, "a hook receipt was forwarded: \(recorder.events.map(\.hookEventName))")
            try expect(logOnly.events.isEmpty, "a log receipt was forwarded: \(logOnly.events.map(\.hookEventName))")
        }
    }

    // CODEX-08 (masko-desktop Codex interrupt history): Escape did not stop the mascot.
    func testAnInterruptedStopAlwaysReachesTheSession() async {
        let names = ["Stop", "UserPromptSubmit", "PreToolUse", "SessionStart", "PostToolUse"]
        await forAllAsync(generate: { g in g.array(0...8) { g in (g.pick(names), g.optional { _ in "turn-1" }) } }) { history in
            let recorder = Recorder()
            let session = "codex-i-\(UUID().uuidString)"
            for (name, task) in history {
                recorder.source.handleHookEvent(AgentEvent(hookEventName: name, sessionId: session, source: "codex-cli", reason: "interrupted", taskId: task))
            }
            recorder.events.removeAll()
            recorder.source.routeFromJSONL(AgentEvent(hookEventName: "Stop", sessionId: session, source: "codex-cli", reason: "interrupted", taskId: "turn-1"))
            await recorder.settle()
            try expectEqual(recorder.events.map(\.reason), ["interrupted"], "after \(history)")
        }
    }

    // CODEX-09 (masko-desktop Codex dedup history): with hooks and log tailing both on, events arrived twice.
    func testAnEventSeenOnBothPathsIsPublishedOnceAndLogOnlyEventsStillArrive() async {
        let kinds = ["PreToolUse", "PostToolUse", "PermissionRequest", "UserPromptSubmit", "Stop", "PreCompact"]
        await forAllAsync(generate: { g in
            g.array(1...6) { g -> (kind: String, tool: String?, task: String?, both: Bool) in
                let kind = g.pick(kinds)
                // Tool events always carry their call id; lifecycle events may not.
                let tool = kind.contains("Tool") || kind == "PermissionRequest" ? "call-\(g.identifier())" : nil
                return (kind, tool, g.optional(0.5) { "turn-\($0.identifier())" }, g.bool(0.7))
            }
        }) { items in
            let recorder = Recorder()
            let session = "codex-d-\(UUID().uuidString)"
            var expected = 0
            for item in items {
                let event = AgentEvent(hookEventName: item.kind, sessionId: session, toolName: "exec_command",
                                       toolUseId: item.tool, source: "codex-cli", taskId: item.task)
                let before = recorder.events.count
                if item.both {
                    if item.kind == "PermissionRequest" { continue }
                    recorder.source.handleHookEvent(event)
                    recorder.source.routeFromJSONL(event)
                    try expectEqual(recorder.events.count - before, 1, "\(item.kind) on both paths")
                } else {
                    recorder.source.routeFromJSONL(AgentEvent(hookEventName: item.kind, sessionId: "log-only-\(session)", toolName: "exec_command",
                                                              toolUseId: item.tool, source: "codex-cli", taskId: item.task))
                    try expect(recorder.events.count - before >= 1, "a log-only \(item.kind) was dropped")
                }
                expected += 1
            }
            try expect(recorder.events.count >= expected, "events lost")
        }
    }

    // CODEX-09 (masko-desktop Codex dedup history): the log copy arriving first doubled the event.
    // FIXED: the hook path drops what the session log already published.
    func testALogCopyArrivingBeforeTheHookIsNotPublishedTwice() {
        let recorder = Recorder()
        let event = AgentEvent(hookEventName: "PreToolUse", sessionId: "codex-order", toolName: "exec_command", toolUseId: "call-1", source: "codex-cli")
        recorder.source.routeFromJSONL(event)
        recorder.source.handleHookEvent(event)
        XCTAssertEqual(recorder.events.count, 1)
        // Lifecycle events without ids too, either order, one turn at a time.
        for kind in ["UserPromptSubmit", "Stop"] {
            let before = recorder.events.count
            let lifecycle = AgentEvent(hookEventName: kind, sessionId: "codex-order", source: "codex-cli")
            recorder.source.routeFromJSONL(lifecycle)
            recorder.source.handleHookEvent(lifecycle)
            XCTAssertEqual(recorder.events.count - before, 1, kind)
        }
    }

    // MARK: - Session monitor

    private func makeRoot() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("codex-property-\(UUID().uuidString)")
            .appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func rollout(in root: URL, session: String, day: String = "14") throws -> URL {
        let url = root.appendingPathComponent("2026/03/\(day)/rollout-2026-03-14T01-24-49-\(session).jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    private static func append(_ lines: [String], to url: URL) throws {
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        if !FileManager.default.fileExists(atPath: url.path) {
            try data.write(to: url)
            return
        }
        let handle = try FileHandle(forWritingTo: url)
        handle.seekToEndOfFile()
        handle.write(data)
        handle.closeFile()
    }

    private static func sessionId(_ index: Int) -> String {
        String(format: "019cd686-3b91-78a1-9356-%012d", index)
    }

    private static let meta = { (session: String) in
        #"{"type":"session_meta","payload":{"id":"\#(session)","cwd":"/tmp/p","source":"cli","originator":"codex_cli_rs"}}"#
    }

    private static func turn(_ id: String) -> String {
        #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"\#(id)"}}"#
    }

    // CODEX-12 (masko-desktop d547655): polling stopped after launch, so later sessions were never seen.
    func testEveryLineOfAFileCreatedAfterStartIsEmittedOnce() async throws {
        await forAllAsync(runs: 12, generate: { g in
            g.array(1...10) { g in (file: g.int(0...3), turns: g.int(0...3), poll: g.bool(0.6)) }
        }) { steps in
            let root = try self.makeRoot()
            defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
            let watcher = ManualSessionFileWatcher()
            let monitor = CodexSessionMonitor(rootURL: root, bootstrapRecentWindow: 0, watcherFactory: { _ in watcher })
            var turns: [String] = []
            monitor.onEventReceived = { event in if let task = event.taskId { turns.append(task) } }
            monitor.start(bootstrapRecentFiles: false)
            defer { monitor.stop() }
            await watcher.startup()
            var written: [String] = []
            for (index, step) in steps.enumerated() {
                let session = Self.sessionId(step.file)
                let url = try Self.rollout(in: root, session: session)
                let ids = (0..<step.turns).map { "t\(index)-\($0)" }
                let isNew = !FileManager.default.fileExists(atPath: url.path)
                try Self.append((isNew ? [Self.meta(session)] : []) + ids.map(Self.turn), to: url)
                written += ids
                if step.poll { await watcher.poll() }
            }
            await watcher.poll()
            await watcher.poll()
            try expectEqual(turns.sorted(), written.sorted(), "turn starts emitted")
        }
    }

    // CODEX-11 (masko-desktop 5bcfb77, masko-agent 43ed93b): an old file touched after launch was replayed from the top.
    func testOldFilesEmitOnlyWhatIsAppendedAfterStart() async throws {
        await forAllAsync(runs: 10, generate: { g in (old: g.int(1...6), new: g.int(0...4), age: Double(g.int(120...86_400))) }) { input in
            let root = try self.makeRoot()
            defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
            let session = Self.sessionId(7)
            let url = try Self.rollout(in: root, session: session)
            try Self.append([Self.meta(session)] + (0..<input.old).map { Self.turn("old-\($0)") }, to: url)
            try FileManager.default.setAttributes(
                [.creationDate: Date().addingTimeInterval(-input.age), .modificationDate: Date().addingTimeInterval(-input.age)],
                ofItemAtPath: url.path
            )
            let watcher = ManualSessionFileWatcher()
            let monitor = CodexSessionMonitor(rootURL: root, bootstrapRecentWindow: 60, watcherFactory: { _ in watcher })
            var turns: [String] = []
            monitor.onEventReceived = { event in if let task = event.taskId { turns.append(task) } }
            monitor.start()
            defer { monitor.stop() }
            await watcher.startup()
            let appended = (0..<input.new).map { "new-\($0)" }
            if !appended.isEmpty { try Self.append(appended.map(Self.turn), to: url) }
            await watcher.poll()
            await watcher.poll()
            // A file that was not watched yet replays at most its open turn,
            // never the history before launch.
            try expect(appended.reversed().starts(with: turns.reversed()), "emitted \(turns), appended \(appended)")
            try expect(appended.isEmpty || !turns.isEmpty, "nothing emitted for \(appended)")
            let later = (0..<input.new).map { "later-\($0)" }
            turns.removeAll()
            if !later.isEmpty { try Self.append(later.map(Self.turn), to: url) }
            await watcher.poll()
            try expectEqual(turns, later, "lines appended once the file is watched")
        }
    }

    // CODEX-10 (masko-desktop 2543ff9, v0.23.3): old permission requests in the log were replayed at start.
    func testStartNeverReplaysAPermissionRequestFromBeforeLaunch() async throws {
        await forAllAsync(runs: 10, generate: { g in
            g.array(1...8) { g in g.pick(["turn", "permission", "complete", "question"]) }
        }) { history in
            let root = try self.makeRoot()
            defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
            let session = Self.sessionId(9)
            let url = try Self.rollout(in: root, session: session)
            let lines = history.enumerated().map { index, kind -> String in
                switch kind {
                case "turn": return Self.turn("h-\(index)")
                case "permission":
                    return #"{"type":"response_item","payload":{"type":"function_call","name":"exec_command","call_id":"call-\#(index)","arguments":"{\"cmd\":\"git push\",\"sandbox_permissions\":\"require_escalated\"}"}}"#
                case "question":
                    return #"{"type":"event_msg","payload":{"type":"request_user_input","call_id":"q-\#(index)","questions":[{"question":"Pick?","options":[]}]}}"#
                default: return #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"h-\#(index)","last_agent_message":"Done."}}"#
                }
            }
            try Self.append([Self.meta(session)] + lines, to: url)
            let watcher = ManualSessionFileWatcher()
            let monitor = CodexSessionMonitor(rootURL: root, bootstrapRecentWindow: 3_600, watcherFactory: { _ in watcher })
            var events: [AgentEvent] = []
            monitor.onEventReceived = { events.append($0) }
            monitor.start()
            defer { monitor.stop() }
            await watcher.startup()
            await watcher.poll()
            try expect(!events.contains { $0.eventType == .permissionRequest }, "replayed \(events.map(\.hookEventName)) for \(history)")
        }
    }
}
