import Foundation
import XCTest
@testable import masko

/// Replay tests against a captured, sanitized real Claude Code transcript
/// (`Tests/Fixtures/claude-code/transcripts/`). These guard against drift:
/// if a future Claude Code version changes the transcript shape, the parse
/// breaks here before it breaks for users.
@MainActor
final class ClaudeSessionMonitorReplayTests: XCTestCase {

    private func fixtureURL(_ relativePath: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(relativePath)")
    }

    /// Copy the fixture into a temp `<root>/<encoded-cwd>/<sessionId>.jsonl`
    /// layout so the monitor's discovery finds it, then replay it.
    func testReplayRealTranscriptShape() async throws {
        let fixture = fixtureURL("claude-code/transcripts/session-with-turns.jsonl")
        let lines = try String(contentsOf: fixture, encoding: .utf8)
            .split(separator: "\n").map(String.init)
        XCTAssertFalse(lines.isEmpty, "fixture should not be empty")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-replay-\(UUID().uuidString)")
        let projDir = root.appendingPathComponent("-Users-fixture-proj")
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = projDir.appendingPathComponent("fixture-session.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())

        let watcher = ManualSessionFileWatcher()
        let monitor = ClaudeSessionMonitor(
            rootURL: root, discoveryWindow: 3600, watcherFactory: { _ in watcher }
        )
        var stopEvents = 0
        var reads = 0
        monitor.onEventReceived = { if $0.eventType == .stop { stopEvents += 1 } }
        monitor.onTranscriptReadable = { _, _, _ in reads += 1 }
        monitor.start(); defer { monitor.stop() }
        await watcher.startup()

        // Append the fixture line-by-line, polling after each, to mimic the
        // agent writing turns over time.
        let handle = try FileHandle(forWritingTo: file)
        for line in lines {
            handle.seekToEndOfFile()
            handle.write((line + "\n").data(using: .utf8)!)
            await watcher.poll()
        }
        handle.closeFile()

        // The fixture is tool_use, tool_use, end_turn, turn_duration. end_turn
        // does NOT close the turn (it recurs mid-turn); the single turn-end Stop
        // fires on the terminal turn_duration line. The token-read trigger fired
        // on every line that advanced the read offset.
        XCTAssertEqual(stopEvents, 1, "exactly one Stop, fired on turn_duration (not on end_turn)")
        XCTAssertGreaterThan(reads, 0, "token read triggered as turns arrived")
    }

    /// Replays the curated real turn shapes: turn 1 = prompt, tool_use,
    /// tool_result, end_turn, end_turn (the multi-end_turn pattern!),
    /// turn_duration; turn 2 = prompt, tool_use, interrupt. The correct
    /// detection must bracket each turn exactly once - the repeated end_turns in
    /// turn 1 must NOT cause extra opens/closes, turn_duration closes turn 1,
    /// the turn-2 prompt is a fresh open, and the interrupt closes turn 2.
    func testReplayTurnShapesBracketEachTurnExactlyOnce() async throws {
        let fixture = fixtureURL("claude-code/transcripts/turn-shapes.jsonl")
        let lines = try String(contentsOf: fixture, encoding: .utf8)
            .split(separator: "\n").map(String.init)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-shapes-\(UUID().uuidString)")
        let projDir = root.appendingPathComponent("-Users-fixture-proj")
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = projDir.appendingPathComponent("fixture-session.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: Data())

        let watcher = ManualSessionFileWatcher()
        let monitor = ClaudeSessionMonitor(
            rootURL: root, discoveryWindow: 3600, watcherFactory: { _ in watcher }
        )
        var starts = 0, stops = 0
        monitor.onEventReceived = {
            if $0.eventType == .userPromptSubmit { starts += 1 }
            if $0.eventType == .stop { stops += 1 }
        }
        monitor.start(); defer { monitor.stop() }
        await watcher.startup()

        let handle = try FileHandle(forWritingTo: file)
        for line in lines {
            handle.seekToEndOfFile()
            handle.write((line + "\n").data(using: .utf8)!)
            await watcher.poll()
        }
        handle.closeFile()

        XCTAssertEqual(starts, 2, "exactly two turn opens (one per prompt)")
        XCTAssertEqual(stops, 2, "exactly two closes (turn_duration, then interrupt)")
    }

    /// The token ledger must total the fixture's real usage numbers, proving
    /// the parser matches the on-disk shape end to end.
    func testReplayTokenTotalsMatchFixture() throws {
        let fixture = fixtureURL("claude-code/transcripts/session-with-turns.jsonl")
        let lines = try String(contentsOf: fixture, encoding: .utf8)
            .split(separator: "\n").map(String.init)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-replay-tokens-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let transcript = dir.appendingPathComponent("t.jsonl")
        try (lines.joined(separator: "\n") + "\n").data(using: .utf8)!.write(to: transcript)

        let ledger = TokenLedger(database: AppDatabase(directory: dir))
        ledger.recordTranscript(path: transcript.path, sessionId: "fixture-session", cwd: "/p", fallbackModel: nil, allowedRoots: [dir.path])
        ledger.refreshTotals()

        // Assert against the total computed BY HAND from the fixture's three
        // assistant turns - (397+319) + (397+319) + (6621+644) = 8697 - not a
        // number re-derived from the same parser under test. A parser that
        // drifts (wrong usage key, swapped input/output) would still match a
        // self-computed expectation but will fail this literal.
        XCTAssertEqual(ledger.lifetimeTokens, 8697, "ledger total matches the fixture's hand-summed usage")
    }
}
