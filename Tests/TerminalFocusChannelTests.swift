import XCTest
@testable import masko

@MainActor
final class TerminalFocusChannelTests: XCTestCase {
    private var sessions: TerminalFocusSessionReader!
    private var terminalFocusCalls: [TerminalFocusCall] = []
    private var sessionFocusCalls: [String] = []
    private var codexBridgeTargets: [TerminalFocusTarget] = []
    private var codexBridgeResult = false
    private var channel: TerminalFocusChannel!

    override func setUp() async throws {
        sessions = TerminalFocusSessionReader()
        terminalFocusCalls = []
        sessionFocusCalls = []
        codexBridgeTargets = []
        codexBridgeResult = false
        channel = TerminalFocusChannel(
            sessionReader: sessions,
            terminalFocusHandler: { [weak self] terminalPid, shellPid, projectDir in
                self?.terminalFocusCalls.append(TerminalFocusCall(
                    terminalPid: terminalPid,
                    shellPid: shellPid,
                    projectDir: projectDir
                ))
            },
            sessionFocusHandler: { [weak self] session in
                self?.sessionFocusCalls.append(session.id)
            },
            codexBridgeFocusHandler: { [weak self] target in
                self?.codexBridgeTargets.append(target)
                return self?.codexBridgeResult ?? false
            }
        )
    }

    override func tearDown() async throws {
        channel = nil
        sessions = nil
        terminalFocusCalls = []
        sessionFocusCalls = []
        codexBridgeTargets = []
    }

    func testFocusTerminalUsesMatchedSession() {
        sessions.sessions = [
            makeSession(id: "target-session", projectDir: "/target", terminalPid: 123, shellPid: 456)
        ]

        channel.focusTerminal(
            terminalPid: 999,
            shellPid: 888,
            projectDir: "/event",
            sessionId: "target-session",
            source: "codex"
        )

        XCTAssertEqual(sessionFocusCalls, ["target-session"])
        XCTAssertTrue(terminalFocusCalls.isEmpty)
    }

    func testFocusTerminalFallsBackToTerminalWhenSessionIsMissing() {
        channel.focusTerminal(
            terminalPid: 123,
            shellPid: 456,
            projectDir: "/event",
            sessionId: "missing-session",
            source: "claude-code"
        )

        XCTAssertEqual(terminalFocusCalls, [
            TerminalFocusCall(terminalPid: 123, shellPid: 456, projectDir: "/event")
        ])
        XCTAssertTrue(sessionFocusCalls.isEmpty)
    }

    func testFocusSessionReturnsFalseWhenMissing() {
        XCTAssertFalse(channel.focusSession(id: "missing-session"))

        XCTAssertTrue(sessionFocusCalls.isEmpty)
        XCTAssertTrue(terminalFocusCalls.isEmpty)
    }

    func testFocusSessionReturnsTrueAndCallsSessionHandlerWhenFound() {
        sessions.sessions = [
            makeSession(id: "known-session", projectDir: "/known", terminalPid: 12, shellPid: 34)
        ]

        XCTAssertTrue(channel.focusSession(id: "known-session"))

        XCTAssertEqual(sessionFocusCalls, ["known-session"])
        XCTAssertTrue(terminalFocusCalls.isEmpty)
    }

    func testFocusCodexBridgeReturnsInjectedResult() {
        codexBridgeResult = true
        let target = TerminalFocusTarget(sessionId: "codex-session", source: "codex")

        XCTAssertTrue(channel.focusCodexBridge(target: target))

        XCTAssertEqual(codexBridgeTargets.map(\.sessionId), ["codex-session"])
    }

    func testFocusTerminalFallbackUsesCodexBridgeBeforeTerminalFallback() {
        codexBridgeResult = true
        let target = TerminalFocusTarget(
            projectDir: "/codex/project",
            sessionId: "codex-session",
            source: "codex"
        )

        channel.focusTerminalFallback(target: target)

        XCTAssertEqual(codexBridgeTargets.map(\.sessionId), ["codex-session"])
        XCTAssertTrue(terminalFocusCalls.isEmpty)
        XCTAssertTrue(sessionFocusCalls.isEmpty)
    }

    func testFocusTerminalFallbackUsesTerminalWhenCodexBridgeDoesNotHandle() {
        let target = TerminalFocusTarget(
            shellPid: 456,
            projectDir: "/codex/project",
            sessionId: "codex-session",
            source: "codex"
        )

        channel.focusTerminalFallback(target: target)

        XCTAssertEqual(codexBridgeTargets.map(\.sessionId), ["codex-session"])
        XCTAssertEqual(terminalFocusCalls, [
            TerminalFocusCall(terminalPid: nil, shellPid: 456, projectDir: "/codex/project")
        ])
    }

    private func makeSession(
        id: String,
        projectDir: String,
        terminalPid: Int?,
        shellPid: Int?
    ) -> AgentSession {
        AgentSession(
            id: id,
            projectDir: projectDir,
            projectName: URL(fileURLWithPath: projectDir).lastPathComponent,
            agentSource: .codex,
            status: .active,
            eventCount: 1,
            startedAt: Date(),
            lastEventAt: Date(),
            terminalPid: terminalPid,
            shellPid: shellPid
        )
    }
}

@MainActor
private final class TerminalFocusSessionReader: ControlSessionReading {
    var sessions: [AgentSession] = []

    var activeSessions: [AgentSession] {
        sessions.filter { $0.status == .active }
    }

    var runningSessions: [AgentSession] {
        activeSessions.filter { $0.phase == .running }
    }

    var totalActiveSubagents: Int {
        activeSessions.reduce(0) { $0 + $1.activeSubagentCount }
    }

    var totalCompactCount: Int {
        activeSessions.filter { $0.phase == .compacting }.count
    }
}

private struct TerminalFocusCall: Equatable {
    let terminalPid: Int?
    let shellPid: Int?
    let projectDir: String?
}
