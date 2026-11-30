import Foundation
import Network
import XCTest
@testable import masko

/// Rules of the other agent integrations (OpenCode, Grok Build, Kimi Code,
/// Cursor, Hermes) and of the helpers that run IDE command-line tools,
/// checked on generated payloads and event streams.
@MainActor
final class AgentIntegrationPropertyTests: PropertySuite {
    private var store: SessionStore!

    override func setUp() async throws {
        store = SessionStore()
    }

    override func tearDown() async throws {
        store = nil
    }

    private static func openCode(_ event: String, session: String, status: String? = nil, tool: String? = nil) -> OpenCodeEventRequest {
        var object: [String: Any] = ["event": event, "session_id": session]
        if let status { object["status"] = status }
        if let tool { object["tool_use_id"] = tool; object["tool_name"] = "bash" }
        return try! JSONDecoder().decode(OpenCodeEventRequest.self, from: JSONSerialization.data(withJSONObject: object))
    }

    // AGENT-01 (masko-agent OpenCode 1.18.18 integration): a session stayed active after its question was dismissed.
    func testEveryOpenCodeEndOfTurnLeavesTheSessionIdle() {
        let events = ["chat.message", "tool.execute.before", "tool.execute.after", "question.asked", "permission.asked",
                      "question.replied", "question.rejected", "session.idle", "session.status", "session.error"]
        let ends: Set<String> = ["question.rejected", "session.idle", "session.error"]
        forAll(generate: { g in g.array(1...15) { g in (g.pick(events), g.pick(["busy", "idle"]), g.pick(["MessageAbortedError", "Other"])) } }) { stream in
            let session = "oc-\(UUID().uuidString)"
            let source = OpenCodeSource()
            source.onEvent = { event in
                if let sessionEvent = AgentEventLifecycleMapper.sessionEvent(from: event, policy: .openCode) {
                    self.store.recordSessionEvent(sessionEvent)
                }
            }
            source.handle(Self.openCode("session.created", session: session))
            for (index, (name, status, reason)) in stream.enumerated() {
                var object: [String: Any] = ["event": name, "session_id": session, "status": status, "reason": reason, "tool_use_id": "t\(index)"]
                if name.hasPrefix("tool") { object["tool_name"] = "bash" }
                let request = try JSONDecoder().decode(OpenCodeEventRequest.self, from: JSONSerialization.data(withJSONObject: object))
                source.handle(request)
                let phase = self.store.sessions.first { $0.id == session }?.phase
                if ends.contains(name) || (name == "session.status" && status == "idle") {
                    try expectEqual(phase, .idle, "\(name) left the session \(String(describing: phase)) in \(stream)")
                }
            }
        }
    }

    // AGENT-02 (masko-agent OpenCode integration): OpenCode ends a turn twice, so it completed twice.
    func testEachOpenCodeTurnProducesExactlyOneStop() {
        forAll(generate: { g in
            g.array(1...5) { g in (tools: g.int(0...3), notices: g.array(1...4) { g in g.bool() }) }
        }) { turns in
            let source = OpenCodeSource()
            var stops: [String: Int] = [:]
            source.onEvent = { event in if event.eventType == .stop { stops[event.sessionId ?? "", default: 0] += 1 } }
            for (index, turn) in turns.enumerated() {
                let session = "oc-turn-\(index)-\(UUID().uuidString)"
                source.handle(Self.openCode("chat.message", session: session))
                for tool in 0..<turn.tools {
                    source.handle(Self.openCode("tool.execute.before", session: session, tool: "t\(tool)"))
                    source.handle(Self.openCode("tool.execute.after", session: session, tool: "t\(tool)"))
                }
                for statusNotice in turn.notices {
                    source.handle(statusNotice ? Self.openCode("session.status", session: session, status: "idle") : Self.openCode("session.idle", session: session))
                }
                try expectEqual(stops[session], 1, "Stops for a turn with notices \(turn.notices)")
            }
        }
    }

    // AGENT-03 (masko-agent Grok Build integration): the ACP session load omitted its MCP server list.
    nonisolated func testEveryACPSessionLoadCarriesAnMCPServerList() {
        forAll(generate: { g in (g.nastyString(1...20), g.path()) }) { session, folder in
            let params = GrokACPBridge.loadSessionParams(sessionID: session, cwd: folder)
            try expect((params["mcpServers"] as? [Any]) != nil, "no mcpServers array")
            try expectEqual(params["sessionId"] as? String, session, "session id")
            try expectEqual(params["cwd"] as? String, folder, "folder")
            try expect(JSONSerialization.isValidJSONObject(params), "not JSON")
        }
    }

    // AGENT-04 (CHANGELOG 0.35.0): Grok also ran the Claude-compatible hooks, so each event arrived twice.
    nonisolated func testOnlyTheTaggedGrokCopyIsAccepted() {
        let names = ["PreToolUse", "PostToolUse", "SessionStart", "Stop", "UserPromptSubmit", "Notification"]
        forAll(generate: { g in
            (name: g.pick(names), session: g.identifier(), extra: g.jsonObject(depth: 1, keys: 0...3))
        }) { input in
            var raw: [String: Any] = input.extra.filter { !["hook_event_name", "hookEventName", "source"].contains($0.key) }
            raw["hookEventName"] = input.name
            raw["sessionId"] = input.session
            let untagged = try JSONSerialization.data(withJSONObject: raw)
            try expect(LocalServer.isDuplicateGrokCompatibilityHook(untagged), "the untagged Grok copy was accepted")

            var tagged = raw
            tagged["hook_event_name"] = input.name
            tagged["session_id"] = input.session
            tagged["source"] = "grok-build"
            let taggedData = try JSONSerialization.data(withJSONObject: tagged)
            try expect(!LocalServer.isDuplicateGrokCompatibilityHook(taggedData), "the tagged copy was dropped")
            let event = try JSONDecoder().decode(AgentEvent.self, from: taggedData)
            try expectEqual(event.assistantClientKind, .grokBuild, "tagged copy routing")

            let claudeShaped = try JSONSerialization.data(withJSONObject: ["hook_event_name": input.name, "session_id": input.session])
            try expect(!LocalServer.isDuplicateGrokCompatibilityHook(claudeShaped), "a Claude hook was dropped")
        }
    }

    // AGENT-05 (masko-agent Kimi Code 0.36.1 integration): Kimi questions arrive through PreToolUse.
    func testKimiPreToolUseOpensACardOnlyForAskUserQuestion() async {
        await forAllAsync(generate: { g in
            (tool: g.pick(["AskUserQuestion", "Bash", "ReadFile", "askuserquestion", "AskUser", g.identifier()]),
             event: g.pick(["PreToolUse", "PreToolUse", "PostToolUse", "Stop"]))
        }) { input in
            let source = KimiCodeSource()
            var cards = 0
            source.onInteraction = { _ in cards += 1 }
            source.handleHookEvent(AgentEvent(hookEventName: input.event, sessionId: "kimi", toolName: input.tool, toolUseId: "t", source: "kimi-code"))
            for _ in 0..<10 { await Task.yield() }
            try expectEqual(cards, input.event == "PreToolUse" && input.tool == "AskUserQuestion" ? 1 : 0, "\(input)")
        }
    }

    // AGENT-07 (masko-agent Cursor integration): afterAgentResponse text was dropped and subagent hooks were missing.
    func testEveryCursorHookBecomesACanonicalEvent() {
        forAll(generate: { g in (name: g.pick(HookInstaller.cursor.events), text: g.nastyString(1...30), id: g.identifier()) }) { input in
            let source = CursorSource()
            var emitted: [AgentEvent] = []
            source.onEvent = { emitted.append($0) }
            let payload: [String: Any] = ["hook_event_name": input.name, "conversation_id": "cursor-\(input.id)-\(UUID().uuidString)", "text": input.text]
            let event = try JSONDecoder().decode(AgentEvent.self, from: JSONSerialization.data(withJSONObject: payload))
            source.handleHookEvent(event)
            try expectEqual(emitted.count, 1, "\(input.name) dropped")
            try expect(emitted[0].eventType != nil, "\(input.name) stayed \(emitted[0].hookEventName)")
            if input.name == "afterAgentResponse" {
                try expectEqual(emitted[0].lastAssistantMessage, input.text, "response text")
            }
        }
    }

    // AGENT-09 (masko-agent Hermes integration): string tool responses from Hermes were rejected.
    nonisolated func testHermesAndHookPayloadsKeepAnyJSONValueType() {
        forAll(generate: { g in g.json(depth: 2) }) { value in
            let hermes: [String: Any] = ["event": "post_tool_call", "session_id": "h", "tool_name": "terminal", "tool_response": value, "payload": ["result": value]]
            let request = try JSONDecoder().decode(HermesEventRequest.self, from: JSONSerialization.data(withJSONObject: hermes))
            let kept = request.toolResponse.map { $0.mapValues(\.value) } ?? [:]
            if let object = value as? [String: Any] {
                try expect(NSDictionary(dictionary: kept).isEqual(to: object), "object response changed")
            } else if !(value is NSNull) {
                try expect(NSArray(array: [kept["output"] as Any]).isEqual(NSArray(array: [value])), "scalar response lost: \(kept)")
            }
            try expect(request.payload?["result"] != nil || value is NSNull, "payload value lost")

            let hook: [String: Any] = ["hook_event_name": "PostToolUse", "session_id": "s", "tool_response": value]
            let event = try JSONDecoder().decode(AgentEvent.self, from: JSONSerialization.data(withJSONObject: hook))
            if !(value is NSNull) { try expect(event.toolResponse != nil, "hook response lost") }
        }
    }

    // AGENT-10 (masko-agent Hermes integration): the Hermes toast was named after a server's home folder.
    nonisolated func testHermesToastsAreNamedAfterTheConversationNeverTheFolder() throws {
        forAll(generate: { g in
            (source: g.pick(["hermes", "hermes-agent", "codex", "claude-code", "opencode"]),
             title: g.optional { $0.nastyString(1...20) }, project: g.optional { $0.identifier() })
        }) { input in
            let toast = AgentLifecycleResolver.resolve(AgentLifecycleInput(
                kind: .completed, sessionId: "s", source: input.source, projectName: input.project, title: input.title
            )).notificationToast
            let title = try XCTUnwrap(toast?.title)
            if AgentSource(rawSource: input.source) == .hermes {
                try expectEqual(title, input.title ?? "Hermes", "Hermes toast")
            } else if input.title == nil, let project = input.project {
                try expectEqual(title, project, "project fallback")
            }
        }
    }

    // AGENT-11 (masko-agent working tree): Ctrl+C in Hermes left its question card on the Mac.
    func testHermesCancelsCloseExactlyTheirCards() async throws {
        await forAllAsync(runs: 40, generate: { g in
            let ids = Array(Set(g.array(1...4) { $0.identifier() }))
            return (ids: ids, cancels: g.subset(ids) + g.array(0...2) { "unknown-\($0.identifier())" })
        }) { input in
            let source = HermesSource()
            var cards: [String: ConnectorInteraction] = [:]
            var events = 0
            source.onEvent = { _ in events += 1 }
            source.onInteraction = { interaction in
                if let id = interaction.request.toolUseId { cards[id] = interaction }
            }
            for id in input.ids {
                source.handleInteraction(
                    HermesInteractionRequest(kind: .clarify, requestId: id, sessionId: "s", cwd: nil, question: "Ship \(id)?", choices: ["Yes"]),
                    connection: NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
                )
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            for id in input.cancels {
                source.handle(HermesEventRequest(event: "masko_interaction_cancelled", payload: ["request_id": AnyCodable(id)]))
            }
            try await Task.sleep(nanoseconds: 20_000_000)
            try expectEqual(events, 0, "a cancel published an agent event")
            for id in input.ids {
                let alive = cards[id]?.transport.isAlive ?? false
                try expectEqual(alive, !input.cancels.contains(id), "card \(id)")
            }
            source.stop()
        }
    }

    // AGENT-13 (masko-desktop 89c2b36 v0.13.3, a85223d v0.23.5, 1a79356): probing Antigravity's CLI crashed it.
    nonisolated func testIDEsMarkedSkipAutoInstallAreNeverRun() {
        let real = ExtensionInstaller.vscodeConfigs
        XCTAssertTrue(real.contains { $0.skipAutoInstall }, "the table has an IDE to skip")
        for ide in real {
            XCTAssertEqual(ExtensionInstaller.uriScheme(forBundleId: ide.bundleId), ide.scheme, "\(ide.command) must still resolve")
        }
        forAll(generate: { g in g.shuffled(real).map { ide in (ide, g.bool(0.3)) } }) { flagged in
            let configs = flagged.map { ide, skip in
                (bundleId: ide.bundleId, command: ide.command, scheme: ide.scheme, paths: ide.paths, skipAutoInstall: ide.skipAutoInstall || skip)
            }
            var probed: [String] = []
            let statuses = ExtensionInstaller.allIDEStatuses(configs: configs) { ide in
                probed.append(ide.command)
                return .notInstalled
            }
            let skipped = Set(configs.filter(\.skipAutoInstall).map(\.command))
            try expect(skipped.isDisjoint(with: probed), "probed a skipped IDE: \(skipped.intersection(probed))")
            try expect(skipped.isDisjoint(with: statuses.map(\.command)), "a skipped IDE has a status")
            try expect(skipped.isDisjoint(with: ExtensionInstaller.autoInstallTargets(configs).map(\.command)), "install would run a skipped IDE")
        }
    }

    // AGENT-14 (masko-desktop e47dfe9, 64180cd v0.28.13): a hung IDE CLI blocked forever.
    nonisolated func testSafeProcessRunnerReturnsInTimeAndKillsTheChild() {
        forAll(runs: 4, generate: { g in (timeout: Double(g.int(10...25)) / 100, ignoresTerm: g.bool(), marker: "\(g.int(40...49)).\(g.int(100_000...999_999))") }) { input in
            // The marker is the sleep's own argument, so pgrep finds the child itself.
            let script = (input.ignoresTerm ? "trap '' TERM; " : "") + "exec /bin/sleep \(input.marker)"
            let started = Date()
            do {
                _ = try SafeProcessRunner.run(executablePath: "/bin/sh", arguments: ["-c", script], timeout: input.timeout)
                throw PropertyFailure(message: "a command that never exits returned normally")
            } catch SafeProcessRunner.Failure.timedOut {}
            let elapsed = Date().timeIntervalSince(started)
            try expect(elapsed < input.timeout + 1.0, "took \(elapsed) s for a \(input.timeout) s timeout")
            let probe = Process()
            probe.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            probe.arguments = ["-f", "sleep \(input.marker)"]
            let pipe = Pipe()
            probe.standardOutput = pipe
            try probe.run()
            probe.waitUntilExit()
            let survivors = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            try expect(survivors.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "the child still runs: \(survivors)")
        }
    }
}
