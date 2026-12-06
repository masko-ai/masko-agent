import XCTest
@testable import masko

@MainActor
final class ApprovalGuideTests: XCTestCase {
    private func session(_ source: AgentSource, inClaudeApp: Bool) -> AgentSession {
        var session = AgentSession(
            id: UUID().uuidString,
            projectDir: "/tmp/project",
            projectName: "project",
            agentSource: source,
            status: .active,
            phase: .running,
            eventCount: 1,
            startedAt: Date(timeIntervalSince1970: 0),
            lastEventAt: Date(timeIntervalSince1970: 0)
        )
        session.hostSessionId = inClaudeApp ? "local_1" : nil
        return session
    }

    /// A person who approves in a terminal all day got a second card after
    /// every approval. The approval card already answers and jumps there.
    func testATerminalSessionGetsNoSecondCard() {
        XCTAssertFalse(ApprovalGuide.asks(for: session(.claudeCode, inClaudeApp: false)))
        XCTAssertFalse(ApprovalGuide.asks(for: session(.codex, inClaudeApp: false)))
    }

    func testAConversationInTheClaudeAppIsOffered() {
        XCTAssertTrue(ApprovalGuide.asks(for: session(.claudeCode, inClaudeApp: true)))
    }

    /// It was on for everyone: a second card after every approval.
    func testItIsOffUntilThePersonTurnsItOn() throws {
        let suite = "ApprovalGuideTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertFalse(ApprovalGuide.isEnabled(in: defaults))
        defaults.set(true, forKey: ApprovalGuide.defaultsKey)
        XCTAssertTrue(ApprovalGuide.isEnabled(in: defaults))
    }

    func testHermesIsNeverOffered() {
        XCTAssertFalse(ApprovalGuide.asks(for: session(.hermes, inClaudeApp: true)))
    }
}
