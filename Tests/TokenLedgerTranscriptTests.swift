import Foundation
import GRDB
import XCTest
@testable import masko

/// Tests the transcript-driven token recording that the `ClaudeSessionMonitor`
/// now triggers on every poll. The two guarantees that matter:
///   1. Tokens land even if the `Stop` hook never fires (missed-Stop hole).
///   2. The persisted byte offset makes repeated reads idempotent, so a poll
///      and a Stop hook reading the same file never double-count.
final class TokenLedgerTranscriptTests: XCTestCase {

    private var dir: URL!
    private var transcript: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("token-ledger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        transcript = dir.appendingPathComponent("session.jsonl")
        FileManager.default.createFile(atPath: transcript.path, contents: Data())
    }

    override func tearDownWithError() throws {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func makeLedger() -> TokenLedger {
        TokenLedger(database: AppDatabase(directory: dir))
    }

    private func append(_ line: String) {
        let data = (line + "\n").data(using: .utf8)!
        let h = try! FileHandle(forWritingTo: transcript)
        h.seekToEndOfFile(); h.write(data); h.closeFile()
    }

    private func turn(input: Int, output: Int, stopReason: String = "end_turn") -> String {
        """
        {"type":"assistant","sessionId":"s1","cwd":"/p","message":{"role":"assistant","model":"claude-opus-4-8","stop_reason":"\(stopReason)","usage":{"input_tokens":\(input),"output_tokens":\(output),"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}
        """
    }

    func testRecordsTokensFromTranscriptWithoutAnyStopEvent() {
        let ledger = makeLedger()
        append(turn(input: 10, output: 20, stopReason: "tool_use"))
        append(turn(input: 1, output: 2, stopReason: "tool_use"))

        // Simulate the monitor poll trigger - no Stop event involved.
        ledger.recordTranscript(path: transcript.path, sessionId: "s1", cwd: "/p", fallbackModel: nil, allowedRoots: [dir.path])
        ledger.refreshTotals()

        XCTAssertEqual(ledger.lifetimeTokens, 33, "all turns recorded even with no Stop")
        XCTAssertEqual(ledger.tokensForSession("s1"), 33)
    }

    func testRepeatedReadsAreIdempotent() {
        let ledger = makeLedger()
        append(turn(input: 10, output: 20))

        ledger.recordTranscript(path: transcript.path, sessionId: "s1", cwd: "/p", fallbackModel: nil, allowedRoots: [dir.path])
        // Second read (e.g. a Stop hook after the poll) must not double-count.
        ledger.recordTranscript(path: transcript.path, sessionId: "s1", cwd: "/p", fallbackModel: nil, allowedRoots: [dir.path])
        ledger.refreshTotals()

        XCTAssertEqual(ledger.lifetimeTokens, 30, "byte offset prevents double counting")
    }

    func testRecordingUpdatesTotalsCache() throws {
        let database = AppDatabase(directory: dir)
        let ledger = TokenLedger(database: database)
        append(turn(input: 10, output: 20))

        ledger.recordTranscript(path: transcript.path, sessionId: "s1", cwd: "/p", fallbackModel: nil, allowedRoots: [dir.path])

        let cached = try database.dbQueue.read { db in
            (
                try Int.fetchOne(db, sql: "SELECT lifetime_tokens FROM token_totals WHERE key = 'global'") ?? -1,
                try Int.fetchOne(db, sql: "SELECT lifetime_input_tokens FROM token_totals WHERE key = 'global'") ?? -1,
                try Int.fetchOne(db, sql: "SELECT lifetime_output_tokens FROM token_totals WHERE key = 'global'") ?? -1
            )
        }

        XCTAssertEqual(cached.0, 30)
        XCTAssertEqual(cached.1, 10)
        XCTAssertEqual(cached.2, 20)
    }

    func testIncrementalReadsAccumulate() {
        let ledger = makeLedger()
        append(turn(input: 10, output: 0))
        ledger.recordTranscript(path: transcript.path, sessionId: "s1", cwd: "/p", fallbackModel: nil, allowedRoots: [dir.path])

        append(turn(input: 0, output: 5))
        ledger.recordTranscript(path: transcript.path, sessionId: "s1", cwd: "/p", fallbackModel: nil, allowedRoots: [dir.path])
        ledger.refreshTotals()

        XCTAssertEqual(ledger.lifetimeTokens, 15, "only new turns added on the second read")
    }

    func testPartialTrailingLineIsNotConsumedUntilComplete() {
        let ledger = makeLedger()
        // Write a complete turn plus a half-written line with no trailing \n.
        append(turn(input: 10, output: 20))
        let partial = #"{"type":"assistant","sessionId":"s1","message":{"role":"assistant","usage":{"input_tok"#
        let h = try! FileHandle(forWritingTo: transcript)
        h.seekToEndOfFile(); h.write(partial.data(using: .utf8)!); h.closeFile()

        ledger.recordTranscript(path: transcript.path, sessionId: "s1", cwd: "/p", fallbackModel: nil, allowedRoots: [dir.path])
        ledger.refreshTotals()
        XCTAssertEqual(ledger.lifetimeTokens, 30, "only the complete turn counts")

        // Now complete the partial line: it becomes readable, no loss.
        let rest = #"ens":3,"output_tokens":4,"cache_read_input_tokens":0,"cache_creation_input_tokens":0},"stop_reason":"end_turn"}}"# + "\n"
        let h2 = try! FileHandle(forWritingTo: transcript)
        h2.seekToEndOfFile(); h2.write(rest.data(using: .utf8)!); h2.closeFile()

        ledger.recordTranscript(path: transcript.path, sessionId: "s1", cwd: "/p", fallbackModel: nil, allowedRoots: [dir.path])
        ledger.refreshTotals()
        XCTAssertEqual(ledger.lifetimeTokens, 37, "the once-partial turn is counted after completion")
    }
}
