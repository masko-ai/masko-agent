import Foundation
import XCTest
@testable import masko

/// Pure parsing tests for `ClaudeTranscriptMapper` against the on-disk Claude
/// Code transcript shape (verified against v2.1.x).
final class ClaudeTranscriptMapperTests: XCTestCase {

    private func assistantLine(
        stopReason: String,
        input: Int = 10,
        output: Int = 20,
        cacheRead: Int = 100,
        cacheCreation: Int = 5,
        sessionId: String = "sess-1",
        cwd: String = "/Users/x/proj",
        model: String = "claude-opus-4-8"
    ) -> String {
        """
        {"type":"assistant","sessionId":"\(sessionId)","cwd":"\(cwd)","message":{"role":"assistant","model":"\(model)","stop_reason":"\(stopReason)","usage":{"input_tokens":\(input),"output_tokens":\(output),"cache_read_input_tokens":\(cacheRead),"cache_creation_input_tokens":\(cacheCreation)}}}
        """
    }

    func testParsesAssistantTurnWithUsageAndEndTurn() {
        let turn = ClaudeTranscriptMapper.assistantTurn(from: assistantLine(stopReason: "end_turn"))
        let turn1 = try? XCTUnwrap(turn)
        XCTAssertEqual(turn1?.inputTokens, 10)
        XCTAssertEqual(turn1?.outputTokens, 20)
        XCTAssertEqual(turn1?.cacheReadTokens, 100)
        XCTAssertEqual(turn1?.cacheCreationTokens, 5)
        XCTAssertEqual(turn1?.sessionId, "sess-1")
        XCTAssertEqual(turn1?.cwd, "/Users/x/proj")
        XCTAssertEqual(turn1?.model, "claude-opus-4-8")
        XCTAssertEqual(turn1?.endedTurn, true)
        XCTAssertEqual(turn1?.hasTokens, true)
    }

    func testToolUseTurnIsNotEnded() {
        let turn = ClaudeTranscriptMapper.assistantTurn(from: assistantLine(stopReason: "tool_use"))
        XCTAssertEqual(turn?.endedTurn, false, "tool_use means the agent is still working")
    }

    func testUserAndSystemLinesAreNotAssistantTurns() {
        let userLine = #"{"type":"user","sessionId":"s","message":{"role":"user","content":"hi"}}"#
        let systemLine = #"{"type":"system","subtype":"turn_duration","durationMs":1234,"sessionId":"s"}"#
        XCTAssertNil(ClaudeTranscriptMapper.assistantTurn(from: userLine))
        XCTAssertNil(ClaudeTranscriptMapper.assistantTurn(from: systemLine))
    }

    func testUserPromptDetection() {
        // String content = real prompt.
        let stringPrompt = #"{"type":"user","sessionId":"s","isSidechain":false,"message":{"role":"user","content":"hello"}}"#
        XCTAssertTrue(ClaudeTranscriptMapper.isUserPrompt(stringPrompt))

        // Array of text blocks, no tool_result = real prompt (pasted/multi-part).
        let textArrayPrompt = #"{"type":"user","sessionId":"s","message":{"role":"user","content":[{"type":"text","text":"hi"}]}}"#
        XCTAssertTrue(ClaudeTranscriptMapper.isUserPrompt(textArrayPrompt))
    }

    func testCommandWrapperRecordsAreNotUserPrompts() {
        // Claude writes system-injected `user` records for slash commands and
        // local-command output. These are not text the user typed, so they must
        // not be read as new prompts (which would fire a phantom turn reopen).
        let slashCommand = #"{"type":"user","sessionId":"s","message":{"role":"user","content":"<command-name>/compact</command-name>"}}"#
        XCTAssertFalse(ClaudeTranscriptMapper.isUserPrompt(slashCommand))

        let localStdout = #"{"type":"user","sessionId":"s","message":{"role":"user","content":"<local-command-stdout>build ok</local-command-stdout>"}}"#
        XCTAssertFalse(ClaudeTranscriptMapper.isUserPrompt(localStdout))

        // A genuine prompt that merely mentions a command word is still a prompt.
        let realPrompt = #"{"type":"user","sessionId":"s","message":{"role":"user","content":"run the compact command for me"}}"#
        XCTAssertTrue(ClaudeTranscriptMapper.isUserPrompt(realPrompt))
    }

    func testToolResultIsNotUserPrompt() {
        // role:user but content carries a tool_result block = mid-turn, NOT a start.
        let toolResult = #"{"type":"user","sessionId":"s","toolUseResult":{"ok":true},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"done"}]}}"#
        XCTAssertFalse(ClaudeTranscriptMapper.isUserPrompt(toolResult))
    }

    func testInterruptMarkerIsNotAUserPrompt() {
        // Escape writes a user text record - must NOT be read as a new prompt.
        let interrupt = #"{"type":"user","sessionId":"s","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#
        XCTAssertFalse(ClaudeTranscriptMapper.isUserPrompt(interrupt))
    }

    func testRealInterruptIsDetectedButToolUseVariantIsNot() {
        let real = #"{"type":"user","sessionId":"s","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#
        let toolUse = #"{"type":"user","sessionId":"s","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}"#
        XCTAssertTrue(ClaudeTranscriptMapper.isUserInterrupt(real))
        XCTAssertFalse(ClaudeTranscriptMapper.isUserInterrupt(toolUse), "the for-tool-use variant is a tool cancel, not a turn end")
        // And the tool-use variant must also not count as a prompt.
        XCTAssertFalse(ClaudeTranscriptMapper.isUserPrompt(toolUse))
    }

    func testMetaAndSidechainAreNotUserPrompts() {
        let meta = #"{"type":"user","sessionId":"s","isMeta":true,"message":{"role":"user","content":"x"}}"#
        let sidechain = #"{"type":"user","sessionId":"s","isSidechain":true,"message":{"role":"user","content":"x"}}"#
        XCTAssertFalse(ClaudeTranscriptMapper.isUserPrompt(meta))
        XCTAssertFalse(ClaudeTranscriptMapper.isUserPrompt(sidechain))
    }

    func testAssistantAndSystemAreNotUserPrompts() {
        XCTAssertFalse(ClaudeTranscriptMapper.isUserPrompt(assistantLine(stopReason: "end_turn")))
        XCTAssertFalse(ClaudeTranscriptMapper.isUserPrompt(#"{"type":"system","subtype":"turn_duration","sessionId":"s"}"#))
    }

    func testTurnDurationDetection() {
        let line = #"{"type":"system","subtype":"turn_duration","durationMs":1234,"sessionId":"s"}"#
        XCTAssertTrue(ClaudeTranscriptMapper.isTurnDuration(line))
        XCTAssertFalse(ClaudeTranscriptMapper.isTurnDuration(assistantLine(stopReason: "end_turn")))
        // Newer Claude Code ends a turn with the Stop hooks' summary instead.
        XCTAssertTrue(ClaudeTranscriptMapper.isTurnDuration(
            #"{"type":"system","subtype":"stop_hook_summary","sessionId":"s"}"#
        ))
    }

    func testZeroTokenTurnHasNoTokens() {
        let turn = ClaudeTranscriptMapper.assistantTurn(from: assistantLine(stopReason: "end_turn", input: 0, output: 0))
        XCTAssertEqual(turn?.hasTokens, false)
    }

    func testGarbageLineIsIgnored() {
        XCTAssertNil(ClaudeTranscriptMapper.assistantTurn(from: "not json"))
        XCTAssertNil(ClaudeTranscriptMapper.assistantTurn(from: ""))
        XCTAssertFalse(ClaudeTranscriptMapper.isTurnDuration("not json"))
    }

    func testSessionIdFromLineAndFilename() {
        XCTAssertEqual(ClaudeTranscriptMapper.sessionId(from: assistantLine(stopReason: "end_turn")), "sess-1")
        let url = URL(fileURLWithPath: "/x/projects/-Users-x/abc-123.jsonl")
        XCTAssertEqual(ClaudeTranscriptMapper.sessionId(fromFileURL: url), "abc-123")
    }
}
