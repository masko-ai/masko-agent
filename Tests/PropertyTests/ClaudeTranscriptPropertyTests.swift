import Darwin
import Foundation
import XCTest
@testable import masko

/// Rules of reading agent files: the JSONL tailer, safe file access, the
/// Claude transcript mapper and monitor, and the token ledger, checked on
/// generated file contents, cuts and record sequences.
@MainActor
final class ClaudeTranscriptPropertyTests: PropertySuite {
    private var sandbox: TestSandbox!

    override func setUp() async throws {
        sandbox = TestSandbox()
    }

    override func tearDown() async throws {
        sandbox.cleanup()
    }

    nonisolated private static func jsonLine(_ g: inout Gen) -> String {
        let object: [String: Any] = ["type": g.pick(["assistant", "user", "system"]), "text": g.nastyString(0...30), "n": g.int(0...999)]
        return String(data: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), encoding: .utf8)!
    }

    nonisolated private static func append(_ data: Data, to url: URL) {
        let handle = try! FileHandle(forWritingTo: url)
        handle.seekToEndOfFile()
        handle.write(data)
        handle.closeFile()
    }

    // MARK: - Tailer

    // CLAUDE-01 (masko-desktop tailer history): a poll inside a multi-byte write dropped the line that closed the turn.
    func testTailerDeliversExactlyTheCompleteLinesWhateverTheByteCuts() {
        forAll(runs: 150, generate: { g -> ([String], [Int]) in
            let lines = g.array(1...12) { Self.jsonLine(&$0) }
            let bytes = Array((lines.joined(separator: "\n") + "\n").utf8)
            return (lines, g.cuts(of: bytes.count, maxPieces: 20))
        }) { lines, cuts in
            let url = self.sandbox.directory.appendingPathComponent("t-\(UUID().uuidString).jsonl")
            FileManager.default.createFile(atPath: url.path, contents: Data())
            var delivered: [String] = []
            let tailer = SessionFileTailer { line, _ in delivered.append(line) }
            defer { tailer.stop() }
            tailer.reconcile(currentFiles: [url]) { _ in .end }
            let bytes = Array((lines.joined(separator: "\n") + "\n").utf8)
            var written = 0
            for size in cuts {
                Self.append(Data(bytes[written..<(written + size)]), to: url)
                written += size
                tailer.recoverPotentialChanges([url])
                let complete = bytes[0..<written].filter { $0 == 0x0A }.count
                try expectEqual(delivered, Array(lines.prefix(complete)), "after \(written) of \(bytes.count) bytes")
            }
            tailer.recoverPotentialChanges([url])
            try expectEqual(delivered, lines, "every line once")
        }
    }

    // CLAUDE-02 (masko-desktop tailer history): a truncated or rewritten transcript left the tailer past its end.
    func testATruncatedOrRewrittenFileIsReadAgainFromTheTop() {
        forAll(runs: 120, generate: { g in
            (old: g.array(1...8) { Self.jsonLine(&$0) }, new: g.array(0...8) { Self.jsonLine(&$0) }.map { "{\"new\":" + $0 + "}" })
        }) { old, new in
            let url = self.sandbox.directory.appendingPathComponent("r-\(UUID().uuidString).jsonl")
            FileManager.default.createFile(atPath: url.path, contents: Data())
            var delivered: [String] = []
            let tailer = SessionFileTailer { line, _ in delivered.append(line) }
            defer { tailer.stop() }
            tailer.reconcile(currentFiles: [url]) { _ in .end }
            Self.append(Data((old.joined(separator: "\n") + "\n").utf8), to: url)
            tailer.recoverPotentialChanges([url])
            try expectEqual(delivered, old, "first content")
            delivered.removeAll()
            // Rewrite in place: same file, new and possibly shorter content.
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 0)
            if !new.isEmpty { handle.write(Data((new.joined(separator: "\n") + "\n").utf8)) }
            try handle.close()
            tailer.processChangedFiles([url])
            try expectEqual(delivered, new, "after rewrite")
            try expect(!delivered.contains(where: old.contains), "an old line came back")
        }
    }

    // MARK: - File access

    // CLAUDE-13 (masko-desktop security pass): symlinked or escaping agent paths made Masko read any file.
    func testAgentFilesAreReadOnlyWhenRegularAndInsideTheirRoot() throws {
        let base = sandbox.directory.appendingPathComponent("tree", isDirectory: true)
        let root = base.appendingPathComponent("root", isDirectory: true)
        let sibling = base.appendingPathComponent("root2", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: sibling, withIntermediateDirectories: true)
        try String(repeating: "x", count: 5_000).write(to: root.appendingPathComponent("big.jsonl"), atomically: true, encoding: .utf8)
        try "inside".write(to: root.appendingPathComponent("sub/a.jsonl"), atomically: true, encoding: .utf8)
        try "secret".write(to: sibling.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)
        try "outside".write(to: base.appendingPathComponent("o.jsonl"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link-out.jsonl"), withDestinationURL: sibling.appendingPathComponent("s.jsonl"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("link-in.jsonl"), withDestinationURL: root.appendingPathComponent("sub/a.jsonl"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("dirlink"), withDestinationURL: sibling)
        XCTAssertEqual(mkfifo(root.appendingPathComponent("pipe.jsonl").path, 0o600), 0)

        let candidates = [
            "big.jsonl", "sub/a.jsonl", "link-out.jsonl", "link-in.jsonl", "dirlink/s.jsonl", "pipe.jsonl",
            "sub", "missing.jsonl", "../root2/s.jsonl", "sub/../../o.jsonl", "sub/../big.jsonl", "./sub/a.jsonl",
        ]
        forAll(generate: { g in
            (name: g.pick(candidates), relative: g.bool(0.1), maxBytes: g.int(1...6_000), missingRoot: g.bool(0.1), siblingAsRoot: g.bool(0.1))
        }) { input in
            let path = input.relative ? input.name : root.path + "/" + input.name
            let rootPath = input.missingRoot ? base.appendingPathComponent("nope").path : (input.siblingAsRoot ? sibling.path : root.path)
            let data = AgentFileAccess.readTrusted(path: path, allowedRoots: [rootPath], maxBytes: input.maxBytes)

            // The rule, from the file system itself.
            var info = stat()
            let isRegular = lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
            let real = AgentFileAccess.realPath(path)
            let realRoot = AgentFileAccess.realPath(rootPath)
            let inside = real != nil && realRoot != nil && (real! == realRoot! || real!.hasPrefix(realRoot! + "/"))
            let readable = path.hasPrefix("/") && isRegular && inside
            try expectEqual(data != nil, readable, "\(input.name) under \(rootPath)")
            if let data { try expect(data.count <= input.maxBytes, "read past the cap") }
        }
    }

    // MARK: - Transcript mapper and monitor

    nonisolated private static func userRecord(_ content: Any, meta: Bool = false, sidechain: Bool = false) -> String {
        var object: [String: Any] = ["type": "user", "sessionId": "s1", "message": ["role": "user", "content": content]]
        if meta { object["isMeta"] = true }
        if sidechain { object["isSidechain"] = true }
        return String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    // CLAUDE-03 (masko-desktop transcript history): command wrapper records were read as user prompts.
    nonisolated func testOnlyTypedPromptsAreUserPrompts() {
        forAll(runs: 400, generate: { g -> (String, Bool) in
            var text = g.nastyString(1...30)
            while text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") { text = "a" + text }
            switch g.int(0..<9) {
            case 0: return (Self.userRecord(text), true)
            case 1: return (Self.userRecord([["type": "text", "text": text]]), true)
            case 2: return (Self.userRecord([["type": "tool_result", "tool_use_id": "t", "content": text]]), false)
            case 3: return (Self.userRecord(text, meta: true), false)
            case 4: return (Self.userRecord(text, sidechain: true), false)
            case 5: return (Self.userRecord(g.pick(["[Request interrupted by user]", "[Request interrupted by user for tool use]"])), false)
            case 6: return (Self.userRecord("<command-name>/\(g.identifier())</command-name>\n<command-args>\(text)</command-args>"), false)
            case 7: return (Self.userRecord(g.pick(["<local-command-stdout>", "<local-command-stderr>", "<local-command-caveat>"]) + text), false)
            default: return (Self.userRecord([["type": "text", "text": "<command-message>\(g.identifier())</command-message>"]]), false)
            }
        }) { line, expected in
            try expectEqual(ClaudeTranscriptMapper.isUserPrompt(line), expected, line)
        }
    }

    // CLAUDE-04 (masko-desktop dc66083): end_turn closed turns that were still running.
    func testTurnEventsAlternateAndCloseOnlyOnTheRealTurnEnds() async throws {
        await forAllAsync(runs: 25, generate: { g in
            g.array(1...14) { g in (kind: g.pick(["prompt", "tool_use", "end_turn", "tool_result", "duration", "interrupt"]), subagent: g.bool(0.2)) }
        }) { steps in
            let root = self.sandbox.directory.appendingPathComponent("claude-\(UUID().uuidString)")
            let project = root.appendingPathComponent("-Users-x-proj")
            let session = "s-\(UUID().uuidString.prefix(8))"
            try FileManager.default.createDirectory(at: project.appendingPathComponent("\(session)/subagents"), withIntermediateDirectories: true)
            let main = project.appendingPathComponent("\(session).jsonl")
            let sub = project.appendingPathComponent("\(session)/subagents/agent-1.jsonl")
            FileManager.default.createFile(atPath: main.path, contents: Data())
            FileManager.default.createFile(atPath: sub.path, contents: Data())
            let watcher = ManualSessionFileWatcher()
            let monitor = ClaudeSessionMonitor(rootURL: root, discoveryWindow: 3_600, dateProvider: Date.init, watcherFactory: { _ in watcher })
            var events: [AgentEvent] = []
            monitor.onEventReceived = { events.append($0) }
            monitor.start()
            defer { monitor.stop() }
            await watcher.startup()
            var lastKind: HookEventType?
            for step in steps {
                let line: String
                switch step.kind {
                case "prompt": line = #"{"type":"user","sessionId":"\#(session)","message":{"role":"user","content":"go"}}"#
                case "tool_result": line = #"{"type":"user","sessionId":"\#(session)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","content":"ok"}]}}"#
                case "duration": line = #"{"type":"system","subtype":"turn_duration","durationMs":5,"sessionId":"\#(session)"}"#
                case "interrupt": line = #"{"type":"user","sessionId":"\#(session)","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#
                default: line = #"{"type":"assistant","sessionId":"\#(session)","message":{"role":"assistant","stop_reason":"\#(step.kind)","usage":{"input_tokens":1,"output_tokens":1}}}"#
                }
                let before = events.count
                Self.append(Data((line + "\n").utf8), to: step.subagent ? sub : main)
                await watcher.poll()
                let new = events[before...].map { $0.eventType }
                if step.subagent {
                    try expect(new.isEmpty, "a subagent record moved the parent's turn: \(new)")
                    continue
                }
                for type in new {
                    try expect(type != lastKind, "two \(String(describing: type)) in a row in \(steps)")
                    lastKind = type
                }
                if new.contains(.stop) {
                    try expect(["prompt", "duration", "interrupt"].contains(step.kind), "\(step.kind) closed the turn")
                }
                if step.kind == "end_turn" || step.kind == "tool_result" {
                    try expect(!new.contains(.stop), "\(step.kind) closed the turn")
                }
            }
        }
    }

    // CLAUDE-15 (masko-desktop 3ea072d, v0.38.2): the retired plugin's hooks reached Claude; one bad source broke loading.
    nonisolated func testUnknownOrRetiredSourceTagsNeverRouteToClaudeAndStillLoad() throws {
        forAll(runs: 300, generate: { g -> String in
            g.pick(["masko-claude-plugin", "claude-plugin", "cowork", "masko-for-claude", "claude-desktop", "claude_code_plugin", g.identifier(), g.nastyString(1...12)])
        }) { tag in
            let event = AgentEvent(hookEventName: "PreToolUse", sessionId: "s", source: tag)
            let isClaudeTag = ["claude-code", "claude"].contains(tag.lowercased())
            try expectEqual(event.assistantClientKind == .claude, isClaudeTag, "tag \(tag)")
        }
        var g = Gen(seed: PropertySeeds.standard[2])
        for _ in 0..<50 {
            let sources = g.array(1...6) { g in g.bool(0.5) ? g.pick(AgentSource.allCases).rawValue : g.pick(["claudeCowork", "maskoPlugin", g.identifier()]) }
            let json = "[" + sources.enumerated().map { index, source in
                #"{"id":"s\#(index)","status":"active","eventCount":1,"startedAt":0,"agentSource":"\#(source)"}"#
            }.joined(separator: ",") + "]"
            let decoded = try JSONDecoder().decode([AgentSession].self, from: Data(json.utf8))
            XCTAssertEqual(decoded.map(\.agentSource), sources.map { AgentSource(rawValue: $0) ?? .unknown })
        }
    }

    // MARK: - Tokens

    nonisolated private static func turn(_ input: Int, _ output: Int, _ text: String) -> String {
        #"{"type":"assistant","sessionId":"s1","cwd":"/p","note":"\#(text)","message":{"role":"assistant","model":"m","stop_reason":"tool_use","usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}"#
    }

    // CLAUDE-06 (masko-desktop dc66083): tokens were lost without a Stop and doubled with one.
    func testLedgerCountsEveryTranscriptTurnExactlyOnceWhateverTheReads() throws {
        forAll(runs: 30, generate: { g -> ([String], [Int], [Int]) in
            let lines = g.array(1...8) { g -> String in
                g.bool(0.75) ? Self.turn(g.int(0...500), g.int(1...500), g.pick(["é", "😀", "x", "中文"])) : #"{"type":"user","message":{"role":"user","content":"hi"}}"#
            }
            let bytes = (lines.joined(separator: "\n") + "\n").utf8.count
            return (lines, g.cuts(of: bytes, maxPieces: 10), g.array(1...10) { $0.int(1...2) })
        }) { lines, cuts, reads in
            let folder = self.sandbox.directory.appendingPathComponent("ledger-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let transcript = folder.appendingPathComponent("s.jsonl")
            FileManager.default.createFile(atPath: transcript.path, contents: Data())
            let ledger = TokenLedger(database: AppDatabase(directory: folder))
            let session = "ledger-\(UUID().uuidString)"
            let bytes = Array((lines.joined(separator: "\n") + "\n").utf8)
            let totals = lines.map { line -> Int in
                guard let turn = ClaudeTranscriptMapper.assistantTurn(from: line) else { return 0 }
                return turn.inputTokens + turn.outputTokens
            }
            func read() {
                ledger.recordTranscript(path: transcript.path, sessionId: session, cwd: "/p", fallbackModel: nil, allowedRoots: [folder.path])
            }
            var written = 0
            for (index, size) in cuts.enumerated() {
                Self.append(Data(bytes[written..<(written + size)]), to: transcript)
                written += size
                for _ in 0..<reads[index % reads.count] { read() }
                let complete = bytes[0..<written].filter { $0 == 0x0A }.count
                try expect(ledger.tokensForSession(session) <= totals.prefix(complete).reduce(0, +), "counted a partial line")
            }
            read()
            read()
            try expectEqual(ledger.tokensForSession(session), totals.reduce(0, +), "total")
        }
    }
}
