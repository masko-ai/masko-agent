import XCTest
@testable import masko

/// The doctor checks only the agents the person connected. Found in the
/// running dev app: `get_diagnostics` reported Codex, Cursor, Kimi Code,
/// Grok Build and OpenCode, never connected, as broken connections that
/// "Repair connections" would fix by connecting them.
final class ConnectionDoctorIntentTests: XCTestCase {
    func testClaudeCodeIsCheckedUnlessDisconnected() {
        XCTAssertTrue(ConnectionDoctor.connectionIntended(.claudeCode, connected: false, explicitlyDisconnected: false))
        XCTAssertFalse(ConnectionDoctor.connectionIntended(.claudeCode, connected: true, explicitlyDisconnected: true))
    }

    func testOtherAgentsAreCheckedOnlyOnceConnected() {
        for agent in AgentConnectionTarget.allCases where agent != .claudeCode {
            XCTAssertFalse(ConnectionDoctor.connectionIntended(agent, connected: false, explicitlyDisconnected: false), "\(agent)")
            XCTAssertTrue(ConnectionDoctor.connectionIntended(agent, connected: true, explicitlyDisconnected: false), "\(agent)")
            XCTAssertFalse(ConnectionDoctor.connectionIntended(agent, connected: true, explicitlyDisconnected: true), "\(agent)")
        }
    }

    func testANotConnectedAgentIsNotAProblem() {
        let check = ConnectionDoctor.notConnectedCheck(.codex)
        XCTAssertEqual(check.status, .ok)
        XCTAssertFalse(check.canAutoFix)
        let report = ConnectionDoctor.textReport([check])
        XCTAssertTrue(report.hasPrefix("0 error(s), 0 warning(s), 1 ok."), report)
        XCTAssertFalse(report.contains("Repair"), report)
    }
}
