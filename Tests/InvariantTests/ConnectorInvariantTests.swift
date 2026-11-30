import Foundation
import Network
import XCTest
@testable import masko

/// Invariants I26, I27, I29 to I32 and I38: reply-once transports, the
/// connectors' maps of open requests, hook routing, source names, the hook
/// versus fallback dedupes and connector leases. Real code throughout; the
/// only seam added is ClaudeCodeSource's clock.
@MainActor
final class ConnectorInvariantTests: PropertySuite {

    private static func sequences<T>(of alphabet: [T], upTo length: Int) -> [[T]] {
        var all: [[T]] = [[]]
        var layer: [[T]] = [[]]
        for _ in 0..<length {
            layer = layer.flatMap { prefix in alphabet.map { prefix + [$0] } }
            all += layer
        }
        return all
    }

    /// Lets the main queue run what was queued so far (closes reported with
    /// `onMainQueue`, connector Tasks).
    private func drainMain() async {
        for _ in 0..<3 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    // MARK: - I26: every watcher of a reply-once request hears the remote close

    private enum ReplyOp: CaseIterable { case watch1, watch2, watchEnd, resolve, close }

    /// PROVED up to length 5 (3905 sequences over 5 operations): a watcher
    /// registered while the request is open runs exactly once if the agent
    /// closed it and never if Masko replied; one registered after the end
    /// runs at once; an end watcher runs once either way; resolve wins once.
    /// Was: one handler slot, so a second watcher replaced the first.
    func testI26_EveryWatcherRunsOnceWhenTheAgentClosesFirst_exhaustiveUpTo5() {
        for ops in Self.sequences(of: ReplyOp.allCases, upTo: 5) {
            let reply = ReplyOnce()
            var runs: [Int] = []
            var expected: [Int] = []
            var pending: [Int] = []
            var pendingEnd: [Int] = []
            var open = true
            var resolvedCount = 0
            for op in ops {
                switch op {
                case .watch1, .watch2, .watchEnd:
                    let index = runs.count
                    runs.append(0)
                    expected.append(open ? 0 : 1)
                    if open { op == .watchEnd ? pendingEnd.append(index) : pending.append(index) }
                    if op == .watchEnd {
                        reply.onEnd { runs[index] += 1 }
                    } else {
                        reply.onRemoteClose { runs[index] += 1 }
                    }
                case .resolve:
                    let won = reply.resolve()
                    XCTAssertEqual(won, open, "\(ops)")
                    if won { resolvedCount += 1 }
                    if open { pendingEnd.forEach { expected[$0] = 1 } }
                    open = false
                    pending.removeAll()
                    pendingEnd.removeAll()
                case .close:
                    reply.closeFromRemote()
                    if open { (pending + pendingEnd).forEach { expected[$0] = 1 } }
                    open = false
                    pending.removeAll()
                    pendingEnd.removeAll()
                }
                XCTAssertEqual(runs, expected, "\(ops)")
                XCTAssertEqual(reply.isAlive, open, "\(ops)")
            }
            XCTAssertLessThanOrEqual(resolvedCount, 1)
        }
    }

    /// The suspected counterexample, now holding on the real transport: two
    /// parties watch, the agent hangs up (Hermes reports it like a source
    /// close), both hear it.
    func testI26_TheConnectorAndControlBothHearTheHangUp() async {
        let transport = HermesQuestionTransport(connection: NWConnection(host: "127.0.0.1", port: 9, using: .tcp), question: "Q?")
        var heard: [String] = []
        transport.onRemoteClose { heard.append("connector") }
        transport.onRemoteClose { heard.append("control") }
        transport.closeFromSource()
        await drainMain()
        XCTAssertEqual(heard.sorted(), ["connector", "control"])
    }

    // MARK: - I27: a connector's map holds exactly the unanswered requests

    private enum MapOp: Hashable, CustomStringConvertible {
        case ask(String), answer(String), dismiss(String), agentClosed(String), cancelledEvent(String), stop
        var description: String {
            switch self {
            case .ask(let id): return "ask(\(id))"
            case .answer(let id): return "answer(\(id))"
            case .dismiss(let id): return "dismiss(\(id))"
            case .agentClosed(let id): return "agentClosed(\(id))"
            case .cancelledEvent(let id): return "cancelled(\(id))"
            case .stop: return "stop"
            }
        }
        static let alphabet: [MapOp] = ["a", "b"].flatMap { id in
            [MapOp.ask(id), .answer(id), .dismiss(id), .agentClosed(id), .cancelledEvent(id)]
        } + [.stop]
    }

    private func runHermes(_ ops: [MapOp]) async throws {
        let source = HermesSource()
        var latest: [String: ResponseTransport] = [:]
        var lastInteraction: ConnectorInteraction?
        source.onInteraction = { lastInteraction = $0 }
        for op in ops {
            switch op {
            case .ask(let id):
                lastInteraction = nil
                source.handleInteraction(
                    HermesInteractionRequest(kind: .clarify, requestId: id, sessionId: "s", cwd: nil, question: "Q?", choices: ["Yes"]),
                    connection: NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
                )
                await drainMain()
                latest[id] = try XCTUnwrap(lastInteraction?.transport)
            case .answer(let id): latest[id]?.sendAllowWithUpdatedInput(["answers": ["Q?": "Yes"]])
            case .dismiss(let id): latest[id]?.cancel()
            case .agentClosed(let id): (latest[id] as? HermesQuestionTransport)?.closeFromSource()
            case .cancelledEvent(let id):
                source.handle(HermesEventRequest(event: "masko_interaction_cancelled", payload: ["request_id": AnyCodable(id)]))
            case .stop: source.stop()
            }
            await drainMain()
            let open = Set(latest.filter { $0.value.isAlive }.keys)
            try expectEqual(source.openQuestionIDsForTesting, open, "Hermes after \(ops)")
        }
    }

    private func runOpenCode(_ ops: [MapOp], kind: String) async throws {
        let source = OpenCodeSource()
        var latest: [String: ResponseTransport] = [:]
        var lastInteraction: ConnectorInteraction?
        source.onInteraction = { lastInteraction = $0 }
        for op in ops {
            switch op {
            case .ask(let id):
                lastInteraction = nil
                let json = kind == "question"
                    ? #"{"kind":"question","request_id":"\#(id)","session_id":"s","version":"\#(OpenCodeCompatibility.testedVersion)","questions":[{"question":"Q?","options":[{"label":"Yes"}],"multiple":false}]}"#
                    : #"{"kind":"permission","request_id":"\#(id)","session_id":"s","version":"\#(OpenCodeCompatibility.testedVersion)","permission":"bash","patterns":["ls"]}"#
                let request = try JSONDecoder().decode(OpenCodeInteractionRequest.self, from: Data(json.utf8))
                source.handleInteraction(request, connection: NWConnection(host: "127.0.0.1", port: 9, using: .tcp))
                await drainMain()
                latest[id] = try XCTUnwrap(lastInteraction?.transport)
            case .answer(let id):
                if kind == "question" {
                    latest[id]?.sendAllowWithUpdatedInput(["answers": ["Q?": "Yes"]])
                } else {
                    latest[id]?.sendDecision(.allow)
                }
            case .dismiss(let id): latest[id]?.cancel()
            case .agentClosed(let id): (latest[id] as? SourceClosableTransport)?.closeFromSource()
            case .cancelledEvent(let id):
                let event = kind == "question" ? "question.replied" : "permission.replied"
                source.handle(try JSONDecoder().decode(
                    OpenCodeEventRequest.self,
                    from: Data(#"{"event":"\#(event)","session_id":"s","tool_use_id":"\#(id)"}"#.utf8)
                ))
            case .stop: source.stop()
            }
            await drainMain()
            let open = Set(latest.filter { $0.value.isAlive }.keys)
            try expectEqual(source.openRequestIDsForTesting, open, "OpenCode \(kind) after \(ops)")
        }
    }

    /// PROVED up to length 3 (1464 sequences over 11 operations: ask, answer
    /// on the card, dismiss, agent closes, "cancelled"/"replied" event for
    /// two ids, and stop) for Hermes questions and OpenCode questions and
    /// permissions: after every step the map's keys are exactly the ids whose
    /// latest transport is alive. Was: an answer on the card left its dead
    /// transport in the map, and a replaced Hermes question's late close
    /// removed its successor.
    func testI27_TheMapHoldsExactlyTheOpenRequests_exhaustiveUpTo3() async throws {
        // Length 2 by default; SLOW_PROPERTIES runs length 3.
        for ops in Self.sequences(of: MapOp.alphabet, upTo: PropertySeeds.bound(fast: 2, full: 3)) {
            try await runHermes(ops)
            try await runOpenCode(ops, kind: "question")
            try await runOpenCode(ops, kind: "permission")
        }
    }

    /// HELD on 150 random runs of 4 to 6 operations.
    func testI27_TheMapHoldsExactlyTheOpenRequests_randomUpTo6() async {
        await forAllAsync(runs: 150, generate: { g in g.array(4...6) { $0.pick(MapOp.alphabet) } }) { ops in
            try await self.runHermes(ops)
            try await self.runOpenCode(ops, kind: ops.count % 2 == 0 ? "question" : "permission")
        }
    }

    // MARK: - I29: one owner per hook kind, unique ids

    private static let sourceForKind: [(AgentEvent.AssistantClientKind, String?)] = [
        (.claude, "claude-code"), (.claude, nil), (.codexCLI, "codex-cli"), (.codexDesktop, "codex-desktop"),
        (.codex, "codex"), (.kimiCode, "kimi-code"), (.grokBuild, "grok-build"), (.openCode, "opencode"),
        (.cursor, "cursor"), (.hermes, "hermes"), (.unknown, "something-else"),
    ]

    /// PROVED for every client kind: exactly one hook connector accepts a
    /// hook agent's events; OpenCode and Hermes (their own /v1 routes) and
    /// unknown sources have none. App ids, connector ids and session
    /// sources are pairwise unique.
    func testI29_EachHookKindHasExactlyOneOwnerAndIdsAreUnique() {
        let connectors: [any LocalHookConnector] = [
            ClaudeCodeSource(), CodexSource(), KimiCodeSource(), GrokBuildSource(), CursorSource(),
        ]
        for (kind, source) in Self.sourceForKind {
            let event = AgentEvent(hookEventName: HookEventType.preToolUse.rawValue, sessionId: "s", source: source)
            XCTAssertEqual("\(event.assistantClientKind)", "\(kind)", source ?? "nil")
            let owners = connectors.filter { $0.acceptsHook(event) }.count
            let usesHooks = ![.openCode, .hermes, .unknown].contains(kind)
            XCTAssertEqual(owners, usesHooks ? 1 : 0, "\(kind)")
        }
        let specs = AgentAppSpec.all
        XCTAssertEqual(Set(specs.map(\.id)).count, specs.count)
        XCTAssertEqual(Set(specs.map(\.connectorId)).count, specs.count)
        XCTAssertEqual(Set(specs.map(\.policy.sessionSource)).count, specs.count)
    }

    /// The latent case, now held: with two interaction subscribers, the
    /// second never gets a request the first already answered.
    func testI29_ASecondSubscriberNeverGetsAnAnsweredRequest() async {
        let registry = ConnectorRegistry()
        let source = HermesSource()
        registry.register(source)
        var second = 0
        registry.subscribe(connectorId: source.id, onInteraction: { $0.transport.cancel() })
        registry.subscribe(connectorId: source.id, onInteraction: { _ in second += 1 })
        source.handleInteraction(
            HermesInteractionRequest(kind: .clarify, requestId: "q", sessionId: "s", cwd: nil, question: "Q?", choices: []),
            connection: NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
        )
        await drainMain()
        XCTAssertEqual(second, 0)
    }

    // MARK: - I30: the two source classifiers agree

    /// PROVED for every literal of both tables, in three casings: the hook
    /// kind and AgentSource name the same agent. Was: "claude", "cli",
    /// "vscode", "x_codex_cli" and "cursor-x" were an agent for one and
    /// unknown for the other, "claude_code" and "claudecode" the reverse.
    /// By design a missing source stays different: a live hook without one
    /// is Claude Code, a stored record without one is unknown.
    func testI30_SourceClassifiersAgreeOnEveryLiteral() {
        let literals = [
            "claude-code", "claude", "claude_code", "claudecode", "cursor", "cursor-cli", "cursor-desktop", "cursor-x",
            "codex-desktop", "vscode", "codex-cli", "cli", "my_codex_cli", "codex", "kimi-code", "kimi_code", "kimi",
            "grok-build", "grok_build", "grok", "opencode", "open-code", "open_code", "hermes", "hermes-agent",
            "hermes-desktop", "nous-hermes", "claude-cowork", "", "unknown",
        ]
        func agent(_ kind: AgentEvent.AssistantClientKind) -> AgentSource {
            switch kind {
            case .claude: return .claudeCode
            case .codex, .codexCLI, .codexDesktop: return .codex
            case .kimiCode: return .kimiCode
            case .grokBuild: return .grokBuild
            case .openCode: return .openCode
            case .cursor: return .cursor
            case .hermes: return .hermes
            case .unknown: return .unknown
            }
        }
        for literal in literals {
            for value in [literal, literal.uppercased(), literal.capitalized] {
                let event = AgentEvent(hookEventName: HookEventType.stop.rawValue, source: value)
                XCTAssertEqual(agent(event.assistantClientKind), AgentSource(rawSource: value), value)
            }
        }
        XCTAssertEqual(AgentSource(rawSource: nil), .unknown)
        XCTAssertEqual(AgentEvent(hookEventName: HookEventType.stop.rawValue, source: nil).assistantClientKind, .claude)
    }

    // MARK: - I31: the hook versus fallback dedupe is scoped to one turn

    private enum Arrival: CaseIterable { case hookPrompt, monitorPrompt, hookStop, monitorStop }

    private struct TurnShape: CustomStringConvertible {
        let hookPrompt: Bool
        let hookStop: Bool
        let monitorStopFirst: Bool
        var arrivals: [Arrival] {
            var list: [Arrival] = hookPrompt ? [.hookPrompt, .monitorPrompt] : [.monitorPrompt]
            if !hookStop { return list + [.monitorStop] }
            list += monitorStopFirst ? [.monitorStop, .hookStop] : [.hookStop, .monitorStop]
            return list
        }
        var description: String { "\(arrivals)" }
        static let all: [TurnShape] = [false, true].flatMap { prompt in
            [TurnShape(hookPrompt: prompt, hookStop: false, monitorStopFirst: false),
             TurnShape(hookPrompt: prompt, hookStop: true, monitorStopFirst: false),
             TurnShape(hookPrompt: prompt, hookStop: true, monitorStopFirst: true)]
        }
    }

    /// Forwarded (prompts, stops) per turn.
    private func forwardedPerTurn(_ turns: [TurnShape], gaps: [TimeInterval]) -> [(prompts: Int, stops: Int)] {
        let source = ClaudeCodeSource()
        var clock = Date(timeIntervalSince1970: 1_000_000)
        source.now = { clock }
        var counts = Array(repeating: (prompts: 0, stops: 0), count: turns.count)
        var current = 0
        source.onEvent = { event in
            if event.eventType == .userPromptSubmit { counts[current].prompts += 1 }
            if event.eventType == .stop { counts[current].stops += 1 }
        }
        var gapIndex = 0
        for (turn, shape) in turns.enumerated() {
            current = turn
            for arrival in shape.arrivals {
                if gapIndex > 0 { clock = clock.addingTimeInterval(gaps[gapIndex - 1]) }
                gapIndex += 1
                switch arrival {
                case .hookPrompt:
                    source.handleHookEvent(AgentEvent(hookEventName: HookEventType.userPromptSubmit.rawValue, sessionId: "s", source: "claude-code"))
                case .hookStop:
                    source.handleHookEvent(AgentEvent(hookEventName: HookEventType.stop.rawValue, sessionId: "s", source: "claude-code"))
                case .monitorPrompt:
                    source.routeMonitorEvent(AgentEvent(hookEventName: HookEventType.userPromptSubmit.rawValue, sessionId: "s"))
                case .monitorStop:
                    source.routeMonitorEvent(AgentEvent(hookEventName: HookEventType.stop.rawValue, sessionId: "s", reason: "transcript_turn_end"))
                }
            }
        }
        return counts
    }

    private static func gapLists(_ count: Int) -> [[TimeInterval]] {
        sequences(of: [1, 20, 40] as [TimeInterval], upTo: count).filter { $0.count == count }
    }

    /// PROVED up to bound: 1 and 2 turns, every turn shape (hook prompt
    /// missed or not, hook Stop missed or not, monitor first or not), every
    /// gap between consecutive arrivals in {1 s, 20 s, 40 s} (21,252 runs).
    /// Every turn's start and end reach the app at least once; when the hook
    /// came first and the monitor's copy within the 30 s window, exactly once.
    /// Was: a hook Stop hid the next turn's fallback Stop for 30 s.
    func testI31_ClaudeDedupeIsScopedToOneTurn_exhaustiveTwoTurns() throws {
        for count in 1...2 {
            let shapes = count == 1 ? TurnShape.all.map { [$0] } : TurnShape.all.flatMap { a in TurnShape.all.map { [a, $0] } }
            for turns in shapes {
                let arrivals = turns.flatMap(\.arrivals)
                for gaps in Self.gapLists(arrivals.count - 1) {
                    let counts = forwardedPerTurn(turns, gaps: gaps)
                    var offset = 0
                    for (index, shape) in turns.enumerated() {
                        let local = Array(gaps.dropFirst(offset).prefix(shape.arrivals.count - 1))
                        offset += shape.arrivals.count
                        let label = "\(turns) gaps \(gaps) turn \(index)"
                        try expect(counts[index].prompts >= 1, "lost start: \(label)")
                        try expect(counts[index].stops >= 1, "lost end: \(label)")
                        if shape.hookPrompt, local[0] < 30 {
                            try expectEqual(counts[index].prompts, 1, "double start: \(label)")
                        }
                        if shape.hookStop, !shape.monitorStopFirst, local[local.count - 1] < 30 {
                            try expectEqual(counts[index].stops, 1, "double end: \(label)")
                        }
                    }
                }
            }
        }
    }

    /// FIXED: when the transcript monitor sees a turn end before the Stop
    /// hook arrives, the hook's copy is dropped, so the end is published
    /// once whichever path comes first. Minimal case: monitor Stop, then
    /// hook Stop 1 s later. Was: hooks were never suppressed, so two Stops.
    func testI31_MonitorStopBeforeTheHookIsForwardedOnce() {
        let counts = forwardedPerTurn([TurnShape(hookPrompt: true, hookStop: true, monitorStopFirst: true)], gaps: [1, 1, 1])
        XCTAssertEqual(counts[0].stops, 1)
        // The next turn's hook Stop is its own end, not a copy.
        let two = forwardedPerTurn(Array(repeating: TurnShape(hookPrompt: true, hookStop: true, monitorStopFirst: true), count: 2),
                                   gaps: [1, 1, 1, 1, 1, 1, 1])
        XCTAssertEqual(two.map(\.stops), [1, 1])
        XCTAssertEqual(two.map(\.prompts), [1, 1])
    }

    /// FIXED: a Codex event without a turn id is deduped within its turn
    /// only. Minimal case: hook Stop (turn 1), hook UserPromptSubmit (turn
    /// 2), turn 2's Stop hook lost, session-log Stop for turn 2: published.
    /// Was: the session-scoped key outlived the turn and hid it for 5
    /// minutes. Accepted cost: a session-log Stop of turn 1 that lags behind
    /// turn 2's prompt hook is published too. Current Codex sends a turn id.
    func testI31_CodexStopWithoutTurnIdIsNotHiddenByTheLastTurn() {
        let source = CodexSource()
        var stops = 0
        source.onEvent = { if $0.eventType == .stop { stops += 1 } }
        source.handleHookEvent(AgentEvent(hookEventName: HookEventType.stop.rawValue, sessionId: "s", source: "codex-cli"))
        source.handleHookEvent(AgentEvent(hookEventName: HookEventType.userPromptSubmit.rawValue, sessionId: "s", source: "codex-cli"))
        source.routeFromJSONL(AgentEvent(hookEventName: HookEventType.stop.rawValue, sessionId: "s", source: "codex-cli"))
        XCTAssertEqual(stops, 2)
        // Within one turn the session log's copy is still dropped.
        source.handleHookEvent(AgentEvent(hookEventName: HookEventType.userPromptSubmit.rawValue, sessionId: "s", source: "codex-cli"))
        source.handleHookEvent(AgentEvent(hookEventName: HookEventType.stop.rawValue, sessionId: "s", source: "codex-cli"))
        source.routeFromJSONL(AgentEvent(hookEventName: HookEventType.stop.rawValue, sessionId: "s", source: "codex-cli"))
        XCTAssertEqual(stops, 3)
    }

    // MARK: - I32: short dedupes drop only repeats

    private enum Kind: CaseIterable { case prompt, preTool, postTool, sessionStart, stop, subagent }
    private enum IdMode: CaseIterable { case same, different, none }

    /// PROVED for the bound: 6 event kinds x {same id, different id, no id}
    /// x {distinct event, exact repeat}, sent back to back, for Cursor,
    /// Hermes and OpenCode. Two distinct events are both delivered; an exact
    /// repeat of an event with a key is delivered once. Lifecycle events that
    /// carry nothing else to tell them apart (session start, stop) only have
    /// repeats. Was: OpenCode merged two tool calls without ids, and Cursor
    /// two prompts sent within 2 s.
    func testI32_ShortDedupesDropOnlyRepeats() throws {
        for kind in Kind.allCases {
            for idMode in IdMode.allCases {
                for repeatOnly in [false, true] {
                    if !repeatOnly, [.sessionStart, .stop].contains(kind) { continue }
                    // One id is one event: "distinct with the same id" does not occur.
                    if !repeatOnly, idMode == .same { continue }
                    for agent in ["cursor", "hermes", "opencode"] {
                        let delivered = try deliver(agent: agent, kind: kind, idMode: idMode, repeatOnly: repeatOnly)
                        let label = "\(agent) \(kind) \(idMode) \(repeatOnly ? "repeat" : "distinct")"
                        if repeatOnly {
                            // No key (a tool event without an id) means no dedupe at all.
                            let keyed = idMode != .none || [.prompt, .sessionStart, .stop].contains(kind)
                            if keyed, agent != "hermes" || idMode != .none { try expect(delivered == 1, "repeat delivered \(delivered): \(label)") }
                        } else {
                            try expectEqual(delivered, 2, label)
                        }
                    }
                }
            }
        }
    }

    private func deliver(agent: String, kind: Kind, idMode: IdMode, repeatOnly: Bool) throws -> Int {
        var count = 0
        let ids: [String?] = {
            switch idMode {
            case .same: return ["id-1", "id-1"]
            case .different: return ["id-1", repeatOnly ? "id-1" : "id-2"]
            case .none: return [nil, nil]
            }
        }()
        let texts = repeatOnly ? ["one", "one"] : ["one", "two"]
        let tools = repeatOnly || idMode != .none ? ["Read", "Read"] : ["Read", "Edit"]
        switch agent {
        case "cursor":
            let source = CursorSource()
            source.onEvent = { _ in count += 1 }
            let name: String = {
                switch kind {
                case .prompt: return "beforeSubmitPrompt"
                case .preTool: return "preToolUse"
                case .postTool: return "postToolUse"
                case .sessionStart: return "sessionStart"
                case .stop: return "stop"
                case .subagent: return "subagentStart"
                }
            }()
            for index in 0..<2 {
                source.handleHookEvent(AgentEvent(
                    hookEventName: name, sessionId: "s", cwd: "/p",
                    toolName: kind == .preTool || kind == .postTool ? tools[index] : nil,
                    toolUseId: kind == .prompt ? nil : ids[index], source: "cursor",
                    taskId: kind == .prompt ? ids[index] : nil, prompt: kind == .prompt ? texts[index] : nil
                ))
            }
        case "hermes":
            let source = HermesSource()
            source.onEvent = { _ in count += 1 }
            let name: String = {
                switch kind {
                case .prompt: return "pre_llm_call"
                case .preTool: return "pre_tool_call"
                case .postTool: return "post_tool_call"
                case .sessionStart: return "on_session_start"
                case .stop: return "post_llm_call"
                case .subagent: return "subagent_start"
                }
            }()
            for index in 0..<2 {
                source.handle(HermesEventRequest(
                    event: name, sessionId: "s", cwd: "/p",
                    toolName: kind == .preTool || kind == .postTool ? tools[index] : nil,
                    toolUseId: kind == .prompt ? nil : ids[index],
                    message: texts[index], taskId: kind == .prompt ? ids[index] : nil
                ))
            }
        default:
            let source = OpenCodeSource()
            source.onEvent = { _ in count += 1 }
            let name: String = {
                switch kind {
                case .prompt: return "chat.message"
                case .preTool: return "tool.execute.before"
                case .postTool: return "tool.execute.after"
                case .sessionStart: return "session.created"
                case .stop: return "session.idle"
                case .subagent: return "tool.execute.before"
                }
            }()
            for index in 0..<2 {
                var object: [String: Any] = ["event": name, "session_id": "s", "cwd": "/p", "message": texts[index]]
                if kind == .preTool || kind == .postTool || kind == .subagent { object["tool_name"] = tools[index] }
                if kind != .prompt, let id = ids[index] { object["tool_use_id"] = id }
                source.handle(try JSONDecoder().decode(
                    OpenCodeEventRequest.self,
                    from: JSONSerialization.data(withJSONObject: object)
                ))
            }
        }
        return count
    }

    // MARK: - I38: connector leases balance

    private final class CountingConnector: Connector {
        let id: String
        var starts = 0
        var stops = 0
        var failNextStart = false
        var running: Bool { starts > stops }
        init(id: String) { self.id = id }
        func start() throws {
            if failNextStart {
                failNextStart = false
                throw NSError(domain: "test", code: 1)
            }
            starts += 1
        }
        func stop() { stops += 1 }
    }

    private enum LeaseOp: CaseIterable {
        case acquireA1, acquireB1, acquireA2, releaseA1, releaseB1, releaseA2, failNextStart1, retry, stopAll, replace1
    }

    /// PROVED up to length 4 (11,111 sequences over 10 operations on two
    /// connectors, two owners, failing starts, retry, stopAll and a
    /// replacement register): after every step a connector runs iff the
    /// registry calls it active, start and stop alternate, an active
    /// connector has an owner, and a release after stopAll is a no-op.
    func testI38_ConnectorLeasesBalance_exhaustiveUpTo4() throws {
        for ops in Self.sequences(of: LeaseOp.allCases, upTo: 4) {
            try checkLeases(ops)
        }
    }

    /// HELD on 1500 random runs of 5 to 7 operations.
    func testI38_ConnectorLeasesBalance_randomUpTo7() {
        forAll(runs: 1500, generate: { g in g.array(5...7) { $0.pick(LeaseOp.allCases) } }) { ops in
            try self.checkLeases(ops)
        }
    }

    private func checkLeases(_ ops: [LeaseOp]) throws {
        let registry = ConnectorRegistry()
        var connectors = [CountingConnector(id: "c1"), CountingConnector(id: "c2")]
        var retired: [CountingConnector] = []
        for connector in connectors { registry.register(connector) }
        var leases: [String: ConnectorLease] = [:]
        for op in ops {
            switch op {
            case .acquireA1: leases["a1"] = registry.acquire(connectorId: "c1", ownerId: "a")
            case .acquireB1: leases["b1"] = registry.acquire(connectorId: "c1", ownerId: "b")
            case .acquireA2: leases["a2"] = registry.acquire(connectorId: "c2", ownerId: "a")
            case .releaseA1: if let lease = leases["a1"] { registry.release(lease) }
            case .releaseB1: if let lease = leases["b1"] { registry.release(lease) }
            case .releaseA2: if let lease = leases["a2"] { registry.release(lease) }
            case .failNextStart1: connectors[0].failNextStart = true
            case .retry: registry.retryInactiveDemandedConnectors()
            case .stopAll: registry.stopAll()
            case .replace1:
                let replacement = CountingConnector(id: "c1")
                registry.register(replacement)
                if registry.connector(id: "c1") === replacement {
                    retired.append(connectors[0])
                    connectors[0] = replacement
                }
            }
            for connector in connectors {
                let label = "\(ops) \(connector.id)"
                try expectEqual(connector.running, registry.isActive(connectorId: connector.id), "running vs active: \(label)")
                try expect((0...1).contains(connector.starts - connector.stops), "start/stop: \(label)")
                if registry.isActive(connectorId: connector.id) {
                    try expect(registry.ownerCount(connectorId: connector.id) > 0, "active without owner: \(label)")
                }
            }
            for old in retired { try expect(!old.running, "a replaced connector still runs: \(ops)") }
        }
    }
}
