import XCTest
@testable import masko

final class ClaudeEventAssistantTests: XCTestCase {
    func testAssistantDisplayNameDefaultsToClaude() {
        let event = AgentEvent(hookEventName: HookEventType.sessionStart.rawValue)
        XCTAssertEqual(event.assistantDisplayName, "Claude Code")
    }

    func testAnalyticsSourceDefaultsMissingClaudeSourceToClaudeCode() {
        let event = AgentEvent(hookEventName: HookEventType.sessionStart.rawValue)
        XCTAssertEqual(event.analyticsSource, "claude-code")
    }

    func testAssistantDisplayNameDetectsCodexCLI() {
        let event = AgentEvent(
            hookEventName: HookEventType.sessionStart.rawValue,
            source: "codex-cli"
        )
        XCTAssertEqual(event.assistantDisplayName, "Codex")
    }

    func testAnalyticsSourcePreservesCodexCLI() {
        let event = AgentEvent(
            hookEventName: HookEventType.sessionStart.rawValue,
            source: "codex-cli"
        )
        XCTAssertEqual(event.analyticsSource, "codex-cli")
    }

    func testAssistantDisplayNameDetectsCodexDesktop() {
        let event = AgentEvent(
            hookEventName: HookEventType.sessionStart.rawValue,
            source: "vscode"
        )
        XCTAssertEqual(event.assistantDisplayName, "Codex")
    }

    func testAssistantDisplayNameDetectsCursor() {
        let event = AgentEvent(
            hookEventName: HookEventType.sessionStart.rawValue,
            source: "cursor"
        )
        XCTAssertEqual(event.assistantDisplayName, "Cursor")
    }

    func testAnalyticsSourceInfersCursorFromCursorHookName() {
        let event = AgentEvent(hookEventName: "beforeSubmitPrompt")
        XCTAssertEqual(event.analyticsSource, "cursor")
    }

    func testAssistantDisplayNameDetectsUnknownExplicitSource() {
        let event = AgentEvent(
            hookEventName: HookEventType.sessionStart.rawValue,
            source: "unknown-tool"
        )
        XCTAssertEqual(event.assistantDisplayName, "Unknown Assistant")
    }
}
