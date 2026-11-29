import XCTest
@testable import masko

/// The Connection Doctor decides "this agent is silent" by matching real-hook
/// diagnostic entries to a source. A wrong match would make it misreport (think
/// Claude is dead while Codex hooks are flowing, or vice versa), so pin the matcher.
@MainActor
final class HookHealthMatcherTests: XCTestCase {
    private func entry(clientKind: String?, source: String?) -> HookDiagnostics.Entry {
        HookDiagnostics.Entry(
            receivedAt: Date(), stage: "local_server_decode",
            hookEventName: "PreToolUse", source: source, assistantClientKind: clientKind,
            sessionId: "s", route: "/hook", connectorId: nil, status: "decoded", detail: nil
        )
    }

    func testClaudeEntryMatchesClaudeOnly() {
        let e = entry(clientKind: "claude", source: nil)
        XCTAssertTrue(AppStore.diagnosticEntry(e, matches: .claudeCode))
        XCTAssertFalse(AppStore.diagnosticEntry(e, matches: .codex))
    }

    /// Claude still runs hooks from the old Masko Cowork plugin when a user
    /// kept it installed. They are not Claude Code activity.
    func testOldCoworkPluginEntryMatchesNeither() {
        let e = entry(clientKind: "unknown", source: "claude-cowork")
        XCTAssertFalse(AppStore.diagnosticEntry(e, matches: .claudeCode))
        XCTAssertFalse(AppStore.diagnosticEntry(e, matches: .codex))
    }

    func testCodexEntryMatchesCodexOnly() {
        let e = entry(clientKind: "codex", source: "codex-cli")
        XCTAssertTrue(AppStore.diagnosticEntry(e, matches: .codex))
        XCTAssertFalse(AppStore.diagnosticEntry(e, matches: .claudeCode))
    }

    func testMatchUsesSourceFieldWhenClientKindAbsent() {
        let e = entry(clientKind: nil, source: "claude-code")
        XCTAssertTrue(AppStore.diagnosticEntry(e, matches: .claudeCode))
        XCTAssertFalse(AppStore.diagnosticEntry(e, matches: .codex))
    }

    func testUnrelatedSourceMatchesNeither() {
        let e = entry(clientKind: "cursor", source: "cursor")
        XCTAssertFalse(AppStore.diagnosticEntry(e, matches: .claudeCode))
        XCTAssertFalse(AppStore.diagnosticEntry(e, matches: .codex))
    }

    func testHermesEntryMatchesHermesOnly() {
        let e = entry(clientKind: "hermes", source: "hermes")
        XCTAssertTrue(AppStore.diagnosticEntry(e, matches: .hermes))
        XCTAssertFalse(AppStore.diagnosticEntry(e, matches: .claudeCode))
        XCTAssertFalse(AppStore.diagnosticEntry(e, matches: .codex))
    }
}
