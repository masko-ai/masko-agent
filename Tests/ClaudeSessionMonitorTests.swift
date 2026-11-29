import Foundation
import XCTest
@testable import masko

/// Behavioural tests for `ClaudeSessionMonitor`: the transcript-truth layer
/// that fixes "mascot stuck working" and unreliable token capture. Drives the
/// monitor deterministically with a hand-run watcher against temp transcript
/// files: `poll()` runs the scan a periodic reconciliation runs.
@MainActor
final class ClaudeSessionMonitorTests: XCTestCase {

    private var root: URL!
    private var watcher: ManualSessionFileWatcher!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-monitor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: - Helpers

    private func projectDir(_ cwd: String = "/Users/x/proj") -> URL {
        // Claude names project folders after the cwd with every "/" as "-".
        let dir = root.appendingPathComponent(cwd.replacingOccurrences(of: "/", with: "-"))
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func append(_ line: String, to fileURL: URL) {
        let data = (line + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: fileURL) {
            h.seekToEndOfFile(); h.write(data); h.closeFile()
        } else {
            try? data.write(to: fileURL)
        }
    }

    private func assistant(_ stopReason: String, session: String, cwd: String = "/Users/x/proj") -> String {
        """
        {"type":"assistant","sessionId":"\(session)","cwd":"\(cwd)","message":{"role":"assistant","model":"claude-opus-4-8","stop_reason":"\(stopReason)","usage":{"input_tokens":5,"output_tokens":7,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}
        """
    }

    /// A genuine user prompt (turn start): string content, no tool_result.
    private func userPrompt(session: String, cwd: String = "/Users/x/proj") -> String {
        """
        {"type":"user","sessionId":"\(session)","cwd":"\(cwd)","isSidechain":false,"message":{"role":"user","content":"do the thing"}}
        """
    }

    /// A mid-turn tool_result user record - must NOT be read as a turn start.
    private func toolResult(session: String, cwd: String = "/Users/x/proj") -> String {
        """
        {"type":"user","sessionId":"\(session)","cwd":"\(cwd)","isSidechain":false,"toolUseResult":{"ok":true},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"done"}]}}
        """
    }

    /// An Escape interrupt record (turn end, not a new prompt). Mirrors the
    /// exact on-disk shape captured from a real transcript.
    private func interrupt(session: String, cwd: String = "/Users/x/proj") -> String {
        """
        {"type":"user","sessionId":"\(session)","cwd":"\(cwd)","isSidechain":false,"message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}
        """
    }

    /// A turn_duration system record (corroborating turn-end signal).
    private func turnDuration(session: String) -> String {
        """
        {"type":"system","subtype":"turn_duration","durationMs":1234,"sessionId":"\(session)"}
        """
    }

    private func makeMonitor(now: @escaping () -> Date = Date.init) -> ClaudeSessionMonitor {
        let watcher = ManualSessionFileWatcher()
        self.watcher = watcher
        return ClaudeSessionMonitor(
            rootURL: root,
            discoveryWindow: 3600,
            dateProvider: now,
            watcherFactory: { _ in watcher }
        )
    }

    /// Starts the monitor and runs the startup scan, as the real watcher does.
    private func start(_ monitor: ClaudeSessionMonitor) async {
        monitor.start()
        await watcher.startup()
    }

    private func poll() async {
        await watcher.poll()
    }

    // MARK: - Both-edge lifecycle (start + end from the transcript)

    func testPromptStartsTurnAndTurnDurationClosesIt() async throws {
        let session = "s-bracket"
        let file = projectDir().appendingPathComponent("\(session).jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())

        let monitor = makeMonitor()
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        await start(monitor)
        defer { monitor.stop() }

        // Prompt: exactly one UserPromptSubmit, immediately (no wait for a tool).
        append(userPrompt(session: session), to: file); await poll()
        XCTAssertEqual(events.map(\.eventType), [.userPromptSubmit])
        XCTAssertEqual(events.first?.assistantClientKind, .claude, "no source tag -> Claude connector")

        // Tool work mid-turn: still active, no new event.
        append(assistant("tool_use", session: session), to: file); await poll()
        XCTAssertEqual(events.map(\.eventType), [.userPromptSubmit])

        // turn_duration is the deterministic close.
        append(turnDuration(session: session), to: file); await poll()
        XCTAssertEqual(events.map(\.eventType), [.userPromptSubmit, .stop])
    }

    func testEndTurnAloneDoesNotCloseTheTurn() async throws {
        // Verified against real transcripts: end_turn recurs mid-turn (e.g.
        // `... end_turn end_turn` then more work), so it must NOT close. Only
        // turn_duration / interrupt / a new prompt close. This is the core fix
        // for the stuck-working bug (end_turn was wrongly treated as terminal,
        // and tool_use re-opened, causing churn).
        let session = "s-endturn"
        let file = projectDir().appendingPathComponent("\(session).jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())

        let monitor = makeMonitor()
        var stops = 0
        monitor.onEventReceived = { if $0.eventType == .stop { stops += 1 } }
        await start(monitor); defer { monitor.stop() }

        append(userPrompt(session: session), to: file); await poll()
        // Multiple end_turns mid-turn - the real-world shape. None should close.
        append(assistant("end_turn", session: session), to: file); await poll()
        append(assistant("end_turn", session: session), to: file); await poll()
        append(assistant("tool_use", session: session), to: file); await poll()
        append(assistant("end_turn", session: session), to: file); await poll()
        XCTAssertEqual(stops, 0, "end_turn (even repeated) must not close the turn")
    }

    func testToolResultRecordIsNotATurnStart() async throws {
        let session = "s-toolresult"
        let file = projectDir().appendingPathComponent("\(session).jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())

        let monitor = makeMonitor()
        var startCount = 0
        monitor.onEventReceived = { if $0.eventType == .userPromptSubmit { startCount += 1 } }
        await start(monitor); defer { monitor.stop() }

        append(userPrompt(session: session), to: file); await poll()
        append(assistant("tool_use", session: session), to: file); await poll()
        append(toolResult(session: session), to: file); await poll()
        append(toolResult(session: session), to: file); await poll()
        XCTAssertEqual(startCount, 1, "tool_result records must not count as new turn starts")
    }

    func testNewPromptClosesPreviousTurnAndOpensNext() async throws {
        // A turn that ended without a turn_duration is closed by the NEXT
        // prompt: prompt1 (open) ... prompt2 (close prev + open new).
        let session = "s-cycle"
        let file = projectDir().appendingPathComponent("\(session).jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())

        let monitor = makeMonitor()
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        await start(monitor); defer { monitor.stop() }

        append(userPrompt(session: session), to: file); await poll()
        append(assistant("end_turn", session: session), to: file); await poll()
        // No turn_duration; the next prompt is what closes turn 1 and opens 2.
        append(userPrompt(session: session), to: file); await poll()
        append(turnDuration(session: session), to: file); await poll()
        XCTAssertEqual(events.map(\.eventType),
                       [.userPromptSubmit, .stop, .userPromptSubmit, .stop],
                       "new prompt closes prior turn then opens a fresh one")
    }

    func testInterruptEndsTheTurnAndDoesNotReopenIt() async throws {
        // Escape during an active turn: must emit a Stop (end), and must NOT be
        // misread as a new UserPromptSubmit (the bug this guards against).
        let session = "s-interrupt"
        let file = projectDir().appendingPathComponent("\(session).jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())

        let monitor = makeMonitor()
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        await start(monitor); defer { monitor.stop() }

        append(userPrompt(session: session), to: file); await poll()
        append(assistant("tool_use", session: session), to: file); await poll()
        // User hits Escape mid-turn.
        append(interrupt(session: session), to: file); await poll()

        XCTAssertEqual(events.map(\.eventType), [.userPromptSubmit, .stop],
                       "interrupt ends the turn; it must not open a new one")
        // The lifecycle adapter skips the done toast only for this reason.
        XCTAssertEqual(events.last?.reason, "interrupted")
    }

    func testInterruptClosesTurnEvenWhenStartWasNeverSeen() async throws {
        // Real-world case from a captured transcript: the session was opened by
        // a real UserPromptSubmit HOOK, so the monitor (which registers files at
        // EOF) never observed the start. An Escape interrupt then arrives. The
        // monitor must still emit a Stop to release the session - it cannot
        // require having seen the open. Regression guard for the "Escape leaves
        // a session stuck running" bug.
        let session = "s-hookopened"
        let file = projectDir().appendingPathComponent("\(session).jsonl")
        // Pre-seed the file with mid-turn content BEFORE the monitor starts, so
        // the monitor registers at EOF and never sees the prompt/tool_use.
        let preexisting = userPrompt(session: session) + "\n"
            + assistant("tool_use", session: session) + "\n"
        try preexisting.data(using: .utf8)!.write(to: file)

        let monitor = makeMonitor()
        var stopCount = 0
        monitor.onEventReceived = { if $0.eventType == .stop { stopCount += 1 } }
        await start(monitor); defer { monitor.stop() }
        await poll() // registers at EOF; no events for the pre-existing lines

        // Now the user hits Escape - the only line the monitor sees.
        append(interrupt(session: session), to: file)
        await poll()

        XCTAssertEqual(stopCount, 1, "interrupt must release a session even if its open was never observed")
    }

    func testKnownIdleSessionDoesNotDoubleEmitOnTurnDuration() async throws {
        // After an end_turn closes the turn (known-idle), the trailing
        // turn_duration system record must NOT emit a second Stop.
        let session = "s-noduplicate"
        let file = projectDir().appendingPathComponent("\(session).jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())

        let monitor = makeMonitor()
        var stopCount = 0
        monitor.onEventReceived = { if $0.eventType == .stop { stopCount += 1 } }
        await start(monitor); defer { monitor.stop() }

        append(userPrompt(session: session), to: file); await poll()
        append(assistant("end_turn", session: session), to: file); await poll()
        append(turnDuration(session: session), to: file); await poll()
        XCTAssertEqual(stopCount, 1, "turn_duration after end_turn must not double-close")
    }

    // MARK: - Symlinks never lead outside the config dir

    func testSymlinkedTranscriptIsNotRead() async throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-monitor-outside-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: outside) }
        FileManager.default.createFile(atPath: outside.path, contents: Data())
        let link = projectDir().appendingPathComponent("s-link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        let monitor = makeMonitor()
        var events: [AgentEvent] = []
        var reads = 0
        monitor.onEventReceived = { events.append($0) }
        monitor.onTranscriptReadable = { _, _, _ in reads += 1 }
        await start(monitor)
        defer { monitor.stop() }

        append(userPrompt(session: "s-link"), to: outside); await poll()
        append(assistant("end_turn", session: "s-link"), to: outside); await poll()
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(reads, 0)
    }

    func testSymlinkedProjectFolderIsNotWalked() async throws {
        let outsideDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-monitor-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outsideDir) }
        let file = outsideDir.appendingPathComponent("s-dir.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("-Users-x-linked"),
            withDestinationURL: outsideDir
        )

        let monitor = makeMonitor()
        var events: [AgentEvent] = []
        monitor.onEventReceived = { events.append($0) }
        await start(monitor)
        defer { monitor.stop() }

        append(userPrompt(session: "s-dir"), to: file); await poll()
        XCTAssertTrue(events.isEmpty)
    }

    // MARK: - Token-read trigger

    func testTriggersTranscriptReadWithPathAndSession() async throws {
        // (throws: uses XCTUnwrap below)
        let session = "s-tok"
        let cwd = "/Users/x/tokproj"
        let file = projectDir(cwd).appendingPathComponent("\(session).jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())

        let monitor = makeMonitor()
        var reads: [(String, String, String?)] = []
        monitor.onTranscriptReadable = { path, sid, c in reads.append((path, sid, c)) }
        await start(monitor); defer { monitor.stop() }

        append(assistant("end_turn", session: session, cwd: cwd), to: file)
        await poll()

        XCTAssertEqual(reads.count, 1)
        let read = try XCTUnwrap(reads.first)
        // /tmp is a symlink to /private/tmp on macOS; compare resolved paths.
        XCTAssertEqual(
            URL(fileURLWithPath: read.0).resolvingSymlinksInPath().path,
            file.resolvingSymlinksInPath().path
        )
        XCTAssertEqual(read.1, session)
        XCTAssertEqual(read.2, cwd)
    }

    // MARK: - Subagent safety

    func testParentClosesOnItsOwnTurnEndRegardlessOfSubagent() async throws {
        // Fix: the parent's working must clear on the parent's OWN turn end
        // (turn_duration), NOT be gated by subagent liveness. A hung or
        // still-writing subagent must never freeze the parent mascot.
        let session = "s-sub-parentcloses"
        let proj = projectDir()
        let mainFile = proj.appendingPathComponent("\(session).jsonl")
        FileManager.default.createFile(atPath: mainFile.path, contents: Data())
        let subDir = proj.appendingPathComponent(session).appendingPathComponent("subagents")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let sub1 = subDir.appendingPathComponent("agent-aaa.jsonl")
        FileManager.default.createFile(atPath: sub1.path, contents: Data())

        let monitor = makeMonitor()
        var stopCount = 0
        monitor.onEventReceived = { if $0.eventType == .stop { stopCount += 1 } }
        await start(monitor); defer { monitor.stop() }

        append(userPrompt(session: session), to: mainFile)
        append(assistant("tool_use", session: session), to: mainFile)
        await poll()
        XCTAssertEqual(stopCount, 0, "parent turn is open")

        // Drive the subagent file with records that WOULD close a turn if they
        // were processed (tool_use then a turn_duration). The isSubagentFile
        // early-return must ignore them entirely, so the parent must NOT close.
        // (Counting only parent stops would miss a broken filter here, since the
        // parent turn is already open and a stray start would be a no-op.)
        append(assistant("tool_use", session: session), to: sub1)
        append(turnDuration(session: session), to: sub1)
        await poll()
        XCTAssertEqual(stopCount, 0, "a subagent turn_duration must never close the parent")

        // Parent's own turn ends (turn_duration) while the subagent file is live.
        append(turnDuration(session: session), to: mainFile)
        await poll()
        XCTAssertEqual(stopCount, 1, "parent closes on its own turn end even with a live subagent")
    }

}
