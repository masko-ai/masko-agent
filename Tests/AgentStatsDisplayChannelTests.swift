import XCTest
@testable import masko

@MainActor
final class AgentStatsDisplayChannelTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!
    private var sessions: SessionStore!
    private var control: NotificationControlComposition!

    override func setUp() async throws {
        try await super.setUp()
        let sessionsFile = LocalStorage.appSupportDir.appendingPathComponent("sessions.json")
        try? FileManager.default.removeItem(at: sessionsFile)

        sandbox = TestSandbox(label: "AgentStatsDisplayChannel")
        notifications = NotificationStore(storageDirectory: sandbox.directory)
        sessions = SessionStore()
        control = NotificationControlComposition(
            notificationStore: notifications,
            sessionStore: sessions
        )
    }

    override func tearDown() async throws {
        notifications.stopTimers()
        sessions.stopTimers()
        sandbox.cleanup()
        notifications = nil
        sessions = nil
        control = nil
        sandbox = nil
        try await super.tearDown()
    }

    func testSessionEventsPublishAgentStatsIntoControlChannel() {
        sessions.recordSessionEvent(AgentSessionEvent(
            sessionId: "s1",
            kind: .running,
            projectDir: "/tmp/project",
            source: .claudeCode
        ))
        control.syncAgentStats()

        let displayState = control.agentStatsChannel.displayState
        XCTAssertTrue(displayState.isVisible)
        XCTAssertEqual(displayState.stats.activeSessionCount, 1)
        XCTAssertEqual(displayState.stats.runningSessionCount, 1)
        XCTAssertEqual(displayState.sourceAppIds, ["claude-code"])
    }

    func testEndedSessionClearsResolvedAgentStats() {
        sessions.recordSessionEvent(AgentSessionEvent(sessionId: "s1", kind: .running, source: .codex))
        control.syncAgentStats()

        sessions.recordSessionEvent(AgentSessionEvent(sessionId: "s1", kind: .ended, source: .codex))
        control.syncAgentStats()

        XCTAssertFalse(control.agentStatsChannel.displayState.isVisible)
        XCTAssertEqual(control.agentStatsChannel.displayState.stats.activeSessionCount, 0)
    }

    func testIdleSessionsStayInStoreButDoNotShowInStatsOverlay() {
        sessions.recordSessionEvent(AgentSessionEvent(sessionId: "s1", kind: .started, source: .cursor))
        control.syncAgentStats()

        XCTAssertEqual(sessions.activeSessions.count, 1)
        XCTAssertFalse(control.agentStatsChannel.displayState.isVisible)
        XCTAssertEqual(control.agentStatsChannel.displayState.stats.activeSessionCount, 0)
        XCTAssertEqual(control.agentStatsChannel.displayState.stats.runningSessionCount, 0)
    }

    func testInactiveAgentSourcesDoNotPublishPersistedSessionStats() {
        sessions.recordSessionEvent(AgentSessionEvent(sessionId: "s1", kind: .running, source: .claudeCode))

        control.setActiveAgentStatsSourceAppIds([])

        let displayState = control.agentStatsChannel.displayState
        XCTAssertFalse(displayState.isVisible)
        XCTAssertEqual(displayState.stats.activeSessionCount, 0)
        XCTAssertEqual(displayState.stats.runningSessionCount, 0)
        XCTAssertEqual(displayState.sourceAppIds, [])
    }

    func testAgentStatsOnlyIncludeAllowedSourceApps() {
        sessions.recordSessionEvent(AgentSessionEvent(sessionId: "claude", kind: .running, source: .claudeCode))
        sessions.recordSessionEvent(AgentSessionEvent(sessionId: "codex", kind: .running, source: .codex))

        control.setActiveAgentStatsSourceAppIds(["codex"])

        let displayState = control.agentStatsChannel.displayState
        XCTAssertTrue(displayState.isVisible)
        XCTAssertEqual(displayState.stats.activeSessionCount, 1)
        XCTAssertEqual(displayState.sourceAppIds, ["codex"])
    }

    func testAgentSourceAppIdsRoundTrip() {
        for source in AgentSource.allCases where source != .unknown {
            XCTAssertEqual(AgentSource(appId: source.appId), source)
        }
        XCTAssertNil(AgentSource(appId: "water"))
        XCTAssertNil(AgentSource(appId: "unknown"))
    }
}
