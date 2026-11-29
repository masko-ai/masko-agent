import XCTest
@testable import masko

@MainActor
final class SessionStoreLifecycleTests: XCTestCase {
    private var store: SessionStore!

    override func setUp() async throws {
        store = SessionStore()
    }

    override func tearDown() async throws {
        store.stopTimers()
        store = nil
    }

    func testNormalizedRunningEventCreatesRunningSession() {
        let sessionId = "normalized-\(UUID().uuidString)"
        store.recordSessionEvent(AgentSessionEvent(
            sessionId: sessionId,
            kind: .running,
            projectDir: "/tmp/project",
            projectName: "project",
            source: .claudeCode
        ))

        let session = store.sessions.first(where: { $0.id == sessionId })
        XCTAssertEqual(session?.phase, .running)
        XCTAssertEqual(session?.agentSource, .claudeCode)
    }

    func testCursorSessionUsesCursorSource() {
        let sessionId = "cursor-\(UUID().uuidString)"
        store.recordSessionEvent(AgentSessionEvent(
            sessionId: sessionId,
            kind: .running,
            projectDir: "/tmp/project",
            projectName: "project",
            source: .cursor
        ))

        let session = store.sessions.first(where: { $0.id == sessionId })
        XCTAssertEqual(session?.phase, .running)
        XCTAssertEqual(session?.agentSource, .cursor)
    }

    func testLastSubagentStopReturnsSessionToIdle() {
        let sessionId = "subagent-\(UUID().uuidString)"
        store.recordSessionEvent(AgentSessionEvent(
            sessionId: sessionId,
            kind: .subagentStarted(id: "worker-1"),
            source: .claudeCode
        ))
        store.recordSessionEvent(AgentSessionEvent(
            sessionId: sessionId,
            kind: .subagentStopped(id: "worker-1"),
            source: .claudeCode
        ))

        let session = store.sessions.first(where: { $0.id == sessionId })
        XCTAssertEqual(session?.activeSubagentCount, 0)
        XCTAssertEqual(session?.phase, .idle)
    }

    func testReloadRemovesLegacyDoctorTestSessions() {
        let realSession = AgentSession(
            id: "real-\(UUID().uuidString)",
            projectDir: "/tmp/project",
            projectName: "project",
            agentSource: .codex,
            status: .active,
            phase: .running,
            eventCount: 1,
            startedAt: Date(),
            lastEventAt: Date()
        )
        let doctorSession = AgentSession(
            id: "doctor-test-\(UUID().uuidString)",
            projectDir: nil,
            projectName: nil,
            agentSource: .claudeCode,
            status: .active,
            phase: .idle,
            eventCount: 1,
            startedAt: Date(),
            lastEventAt: Date()
        )
        LocalStorage.save([doctorSession, realSession], to: "sessions.json")

        store.reloadFromStorage()

        XCTAssertNil(store.sessions.first(where: { $0.id == doctorSession.id }))
        XCTAssertNotNil(store.sessions.first(where: { $0.id == realSession.id }))
    }

    func testSessionRoundTripsThroughSessionsFile() throws {
        let session = AgentSession(
            id: "encoded-\(UUID().uuidString)",
            projectDir: "/tmp/project",
            projectName: "project",
            agentSource: .codex,
            status: .active,
            phase: .running,
            eventCount: 4,
            startedAt: Date(timeIntervalSince1970: 1_761_000_000),
            lastEventAt: Date(timeIntervalSince1970: 1_761_000_100),
            lastToolName: "exec_command",
            activeSubagentCount: 1,
            terminalPid: 42,
            shellPid: 43,
            transcriptPath: "/tmp/t.jsonl"
        )
        let data = try JSONEncoder().encode(session)
        let decoded = try JSONDecoder().decode(AgentSession.self, from: data)
        XCTAssertEqual(decoded.id, session.id)
        XCTAssertEqual(decoded.projectDir, session.projectDir)
        XCTAssertEqual(decoded.agentSource, .codex)
        XCTAssertEqual(decoded.phase, .running)
        XCTAssertEqual(decoded.eventCount, 4)
        XCTAssertEqual(decoded.startedAt, session.startedAt)
        XCTAssertEqual(decoded.lastToolName, "exec_command")
        XCTAssertEqual(decoded.activeSubagentCount, 1)
        XCTAssertEqual(decoded.terminalPid, 42)
        XCTAssertEqual(decoded.shellPid, 43)
        XCTAssertEqual(decoded.transcriptPath, "/tmp/t.jsonl")
    }
}
