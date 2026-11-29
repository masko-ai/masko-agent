import Foundation
import XCTest
@testable import masko

/// Tests the two dumb state mutations the Claude transcript monitor relies on:
/// the launch reset of stale `.running` phases, and the subagent-count clamp.
@MainActor
final class SessionStoreClaudeReconcileTests: XCTestCase {

    private func event(_ kind: AgentSessionEvent.Kind, session: String) -> AgentSessionEvent {
        AgentSessionEvent(sessionId: session, kind: kind, source: .claudeCode)
    }

    func testStopEventReleasesRunningSession() {
        // The monitor's synthesized turn-end event is a `.stop`, which the
        // lifecycle mapper turns into an `.idle` session kind for Claude. This
        // mirrors what reaches SessionStore after the Claude Code AgentSystemApp
        // processes a (real or synthesized) Stop.
        let store = SessionStore()
        store.clearInMemorySessions()
        store.recordSessionEvent(event(.started, session: "s1"))
        store.recordSessionEvent(event(.running, session: "s1"))
        XCTAssertEqual(store.sessions.first?.phase, .running)

        store.recordSessionEvent(event(.idle, session: "s1"))
        XCTAssertEqual(store.sessions.first?.phase, .idle)
        XCTAssertEqual(store.sessions.first?.status, .active, "idle does not end the session")
    }

    func testLaunchResetClearsStaleRunningPhaseAndSubagentCount() {
        // A session persisted as `.running` with live subagents cannot survive a
        // relaunch as truth - the agent that was working is no longer driving
        // this process. normalizeLoadedSessions (run on load) must reset it to
        // `.idle` and zero the subagent count, or the mascot would be pinned
        // "working" forever after a crash mid-turn.
        let stale = AgentSession(
            id: "stale-running-\(UUID().uuidString)",
            projectDir: "/tmp/project",
            projectName: "project",
            agentSource: .claudeCode,
            status: .active,
            phase: .running,
            eventCount: 5,
            startedAt: Date(),
            lastEventAt: Date(),
            activeSubagentCount: 3
        )
        LocalStorage.save([stale], to: "sessions.json")

        let store = SessionStore()
        store.reloadFromStorage()

        let loaded = store.sessions.first { $0.id == stale.id }
        XCTAssertEqual(loaded?.phase, .idle, "stale .running is reset to .idle on load")
        XCTAssertEqual(loaded?.activeSubagentCount, 0, "the stale subagent count is cleared on load")
        XCTAssertEqual(loaded?.status, .active, "the session itself remains active")
    }
}
