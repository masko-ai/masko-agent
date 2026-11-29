import Testing
@testable import masko

/// Tests the source-tag dispatch filter on each concrete connector.
///
/// `acceptsHook(_:)` is used by AppStore's LocalServer dispatcher to route incoming
/// hook payloads to the right connector without double-processing. Getting
/// these filters wrong would either drop events or cause two sources to each
/// process the same event.
///
/// Sources covered:
/// - ``CodexSource``   — accepts its hook/JSONL variants
/// - ``ClaudeCodeSource`` — accepts nil source or `source == "claude-code"`
/// Cloud is not covered here because it is a gateway payload connector, not
/// a hook connector routed by source-tag filtering.
@MainActor
struct ConnectorSourceAcceptsTests {

    // MARK: - Helpers

    /// Build a minimal event with just a source tag. Used to probe acceptsHook(_:).
    private func event(source: String?) -> AgentEvent {
        AgentEvent(hookEventName: "Notification", sessionId: "accepts-test", source: source)
    }

    // MARK: - CodexSource

    @Test func codexRejectsEventsWithNoSourceTag() {
        let source = CodexSource()
        #expect(!source.acceptsHook(event(source: nil)))
    }

    @Test func codexAcceptsCodexCliSourceTag() {
        let source = CodexSource()
        #expect(source.acceptsHook(event(source: "codex-cli")))
    }

    @Test func codexAcceptsCodexDesktopAndGenericCodexSourceTags() {
        let source = CodexSource()
        #expect(source.acceptsHook(event(source: "codex-desktop")))
        #expect(source.acceptsHook(event(source: "codex")))
    }

    @Test func codexRejectsUnrelatedSourceTags() {
        let source = CodexSource()
        #expect(!source.acceptsHook(event(source: "claude-code")))
        #expect(!source.acceptsHook(event(source: "copilot")))
        #expect(!source.acceptsHook(event(source: "masko-cloud")))
        #expect(!source.acceptsHook(event(source: "cursor")))
    }

    // MARK: - ClaudeCodeSource

    @Test func claudeCodeAcceptsNilSource() {
        // Events without a source tag are assumed to be Claude Code.
        let claudeCode = ClaudeCodeSource()
        #expect(claudeCode.acceptsHook(event(source: nil)))
    }

    @Test func claudeCodeRejectsNilSourceCursorHookNames() {
        let claudeCode = ClaudeCodeSource()
        #expect(!claudeCode.acceptsHook(AgentEvent(
            hookEventName: "beforeSubmitPrompt",
            sessionId: "accepts-test",
            source: nil
        )))
    }

    @Test func claudeCodeAcceptsOwnId() {
        let claudeCode = ClaudeCodeSource()
        #expect(claudeCode.acceptsHook(event(source: "claude-code")))
    }

    @Test func claudeCodeRejectsOtherSourceTags() {
        let claudeCode = ClaudeCodeSource()
        #expect(!claudeCode.acceptsHook(event(source: "claude-cowork")))
        #expect(!claudeCode.acceptsHook(event(source: "copilot")))
        #expect(!claudeCode.acceptsHook(event(source: "codex-cli")))
        #expect(!claudeCode.acceptsHook(event(source: "masko-cloud")))
    }

    @Test func claudeCodeRejectsUnknownHookSources() {
        let claudeCode = ClaudeCodeSource()
        #expect(!claudeCode.acceptsHook(event(source: "masko-cloud")))
        #expect(!claudeCode.acceptsHook(event(source: "cursor")))
    }
}
