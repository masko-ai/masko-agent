import XCTest
@testable import masko

@MainActor
final class ControlFocusSurfaceTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!
    private var sessions: FocusSessionReader!
    private var terminalFocusCalls: [TerminalFocusCall] = []
    private var sessionFocusCalls: [String] = []
    private var codexBridgeTargets: [TerminalFocusTarget] = []
    private var codexBridgeResult = false
    private var sessionListOpenCount = 0
    private var jumps: JumpRecorder!
    private var surface: ControlFocusSurface!

    override func setUp() async throws {
        sandbox = TestSandbox()
        notifications = NotificationStore(storageDirectory: sandbox.directory)
        sessions = FocusSessionReader()
        terminalFocusCalls = []
        sessionFocusCalls = []
        codexBridgeTargets = []
        codexBridgeResult = false
        sessionListOpenCount = 0
        jumps = JumpRecorder()
        surface = makeSurface()
    }

    override func tearDown() async throws {
        notifications.stopTimers()
        surface = nil
        notifications = nil
        sessions = nil
        sandbox.cleanup()
        sandbox = nil
    }

    func testFocusCurrentTargetFocusesTopPermissionUsingSessionDirectory() throws {
        recordSession(id: "session-request", projectDir: "/session/project", terminalPid: 111, shellPid: 222)
        let event = AgentEvent(
            hookEventName: "PermissionRequest",
            sessionId: "session-request",
            cwd: "/event/project",
            toolName: "Bash",
            toolInput: ["command": AnyCodable("npm test")],
            toolUseId: "tool-request",
            source: "claude-code",
            terminalPid: 333,
            shellPid: 444
        )
        _ = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: event,
            transport: MockResponseTransport()
        ))

        XCTAssertEqual(surface.focusCurrentTarget(surface: .shortcut), .requestTerminal)

        XCTAssertEqual(terminalFocusCalls, [
            TerminalFocusCall(terminalPid: 333, shellPid: 444, projectDir: "/session/project")
        ])
        XCTAssertTrue(sessionFocusCalls.isEmpty)
        XCTAssertEqual(sessionListOpenCount, 0)
        jumps.expectOne(surface: "shortcut", target: "request", result: "terminal", agent: "claude-code")
    }

    func testFocusCurrentTargetReleasesNativePromptAndUsesCodexBridgeWhenItSucceeds() async throws {
        let transport = FocusNativePromptTransport()
        let event = AgentEvent(
            hookEventName: "PermissionRequest",
            sessionId: "session-codex",
            cwd: "/codex/project",
            toolName: "Bash",
            toolInput: ["command": AnyCodable("npm test")],
            toolUseId: "tool-codex",
            source: "codex"
        )
        _ = try XCTUnwrap(notifications.controlInteractionChannel.add(event: event, transport: transport))
        codexBridgeResult = true

        XCTAssertEqual(surface.focusCurrentTarget(surface: .cardShortcut), .requestCodexBridge)
        jumps.expectOne(surface: "card_shortcut", target: "request", result: "codex_bridge", agent: "codex")

        await Task.yield()
        await Task.yield()
        XCTAssertEqual(transport.releaseCount, 1)
        XCTAssertEqual(transport.cancelCount, 0)
        XCTAssertEqual(codexBridgeTargets.map(\.sessionId), ["session-codex"])
        XCTAssertTrue(terminalFocusCalls.isEmpty)
    }

    func testFocusRequestByIdLooksUpInteractionThroughControlSurface() throws {
        let event = AgentEvent(
            hookEventName: "PermissionRequest",
            sessionId: "surface-session",
            cwd: "/surface/project",
            toolName: "Bash",
            toolInput: ["command": AnyCodable("npm test")],
            toolUseId: "surface-tool",
            source: "claude-code",
            terminalPid: 123,
            shellPid: 456
        )
        let id = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: event,
            transport: MockResponseTransport()
        ))

        XCTAssertEqual(surface.focusRequest(interactionId: id, surface: .mascotCard), .requestTerminal)
        jumps.expectOne(surface: "mascot_card", target: "request", result: "terminal", agent: "claude-code")
        XCTAssertNil(surface.focusRequest(interactionId: UUID(), surface: .mascotCard))
        jumps.expectOne(surface: "mascot_card", target: "request", result: "not_found", agent: nil)

        XCTAssertEqual(terminalFocusCalls, [
            TerminalFocusCall(terminalPid: 123, shellPid: 456, projectDir: "/surface/project")
        ])
    }

    func testFocusCurrentTargetFallsBackToTerminalWhenCodexBridgeDoesNotHandleRequest() throws {
        let event = AgentEvent(
            hookEventName: "PermissionRequest",
            sessionId: "session-codex-fallback",
            cwd: "/codex/fallback",
            toolName: "Bash",
            toolInput: ["command": AnyCodable("npm test")],
            toolUseId: "tool-codex-fallback",
            source: "codex",
            shellPid: 555
        )
        _ = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: event,
            transport: MockResponseTransport()
        ))

        XCTAssertEqual(surface.focusCurrentTarget(surface: .shortcut), .requestTerminal)
        jumps.expectOne(surface: "shortcut", target: "request", result: "terminal", agent: "codex")

        XCTAssertEqual(codexBridgeTargets.map(\.sessionId), ["session-codex-fallback"])
        XCTAssertEqual(terminalFocusCalls, [
            TerminalFocusCall(terminalPid: nil, shellPid: 555, projectDir: "/codex/fallback")
        ])
    }

    func testFocusCurrentTargetFocusesToastSessionAndDismissesToast() {
        recordSession(id: "toast-session", projectDir: "/toast/project", terminalPid: 777, shellPid: 888)
        notifications.controlNotificationChannel.showToast(
            title: "Done",
            sessionId: "toast-session",
            duration: 60
        )
        XCTAssertEqual(notifications.orderedToasts.count, 1)

        XCTAssertEqual(surface.focusCurrentTarget(surface: .shortcut), .toastSession)
        jumps.expectOne(surface: "shortcut", target: "toast", result: "terminal", agent: "claude-code")

        XCTAssertEqual(sessionFocusCalls, ["toast-session"])
        XCTAssertTrue(notifications.orderedToasts.isEmpty)
    }

    func testFocusCurrentTargetFallsBackToMostRecentTerminalSession() {
        recordSession(id: "older", projectDir: "/older", terminalPid: 10, shellPid: 11)
        recordSession(id: "newer-without-terminal", projectDir: "/newer", terminalPid: nil, shellPid: nil)

        XCTAssertEqual(surface.focusCurrentTarget(surface: .shortcut), .recentSession)
        jumps.expectOne(surface: "shortcut", target: "recent_session", result: "terminal", agent: "claude-code")

        XCTAssertEqual(sessionFocusCalls, ["older"])
        XCTAssertEqual(sessionListOpenCount, 0)
    }

    func testFocusCurrentTargetFallsBackToCursorWorkspaceSessionWithoutTerminalPid() {
        recordSession(id: "cursor-workspace", projectDir: "/cursor/project", terminalPid: nil, shellPid: nil, agentSource: .cursor)

        XCTAssertEqual(surface.focusCurrentTarget(surface: .shortcut), .recentSession)
        jumps.expectOne(surface: "shortcut", target: "recent_session", result: "terminal", agent: "cursor")

        XCTAssertEqual(sessionFocusCalls, ["cursor-workspace"])
        XCTAssertEqual(sessionListOpenCount, 0)
    }

    func testFocusSessionByIdRoutesThroughControlReader() {
        recordSession(id: "menu-session", projectDir: "/menu", terminalPid: 21, shellPid: 22)

        XCTAssertTrue(surface.focusSession(id: "menu-session", surface: .shortcut))
        jumps.expectOne(surface: "shortcut", target: "session", result: "terminal", agent: "claude-code")

        XCTAssertEqual(sessionFocusCalls, ["menu-session"])
        XCTAssertTrue(terminalFocusCalls.isEmpty)
        XCTAssertEqual(sessionListOpenCount, 0)
    }

    func testFocusSessionByIdReturnsFalseForMissingSession() {
        XCTAssertFalse(surface.focusSession(id: "missing-session", surface: .shortcut))
        jumps.expectOne(surface: "shortcut", target: "session", result: "not_found", agent: nil)

        XCTAssertTrue(sessionFocusCalls.isEmpty)
        XCTAssertEqual(sessionListOpenCount, 0)
    }

    func testFocusActiveSessionSummaryFocusesSingleActiveSession() {
        recordSession(id: "only-active", projectDir: "/only", terminalPid: 42, shellPid: 43)

        XCTAssertEqual(surface.focusActiveSessionSummary(surface: .statsPill), .activeSession)
        jumps.expectOne(surface: "stats_pill", target: "session", result: "terminal", agent: "claude-code")

        XCTAssertEqual(sessionFocusCalls, ["only-active"])
        XCTAssertEqual(sessionListOpenCount, 0)
    }

    func testFocusActiveSessionSummaryOpensTheAgentsListForMultipleActiveSessions() {
        recordSession(id: "first-active", projectDir: "/first", terminalPid: 10, shellPid: 11)
        recordSession(id: "second-active", projectDir: "/second", terminalPid: 20, shellPid: 21)

        XCTAssertEqual(surface.focusActiveSessionSummary(surface: .statsPill), .sessionList)
        jumps.expectOne(surface: "stats_pill", target: "session_list", result: "list_opened", agent: nil)

        XCTAssertTrue(sessionFocusCalls.isEmpty)
        XCTAssertEqual(sessionListOpenCount, 1)
    }

    func testFocusActiveSessionSummaryDoesNothingWithoutActiveSessions() {
        XCTAssertEqual(surface.focusActiveSessionSummary(surface: .statsPill), .noActiveSession)
        jumps.expectOne(surface: "stats_pill", target: "session", result: "not_found", agent: nil)

        XCTAssertTrue(sessionFocusCalls.isEmpty)
        XCTAssertEqual(sessionListOpenCount, 0)
    }

    func testFocusCurrentTargetDoesNothingWhenNoTerminalTargetExists() {
        recordSession(id: "no-terminal", projectDir: "/none", terminalPid: nil, shellPid: nil)

        XCTAssertEqual(surface.focusCurrentTarget(surface: .shortcut), .nothingToFocus)
        jumps.expectOne(surface: "shortcut", target: "recent_session", result: "not_found", agent: nil)

        XCTAssertTrue(sessionFocusCalls.isEmpty)
        XCTAssertEqual(sessionListOpenCount, 0)
    }

    private func makeSurface() -> ControlFocusSurface {
        let terminalFocusChannel = TerminalFocusChannel(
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
        let interactionSurface = ControlSurfaceTestFactory.interactionSurface(for: notifications)
        let actionRouter = InteractionActionRouter(
            resolver: notifications.controlResponseResolver,
            interactionReader: notifications,
            sessionReader: sessions,
            terminalFocusChannel: terminalFocusChannel
        )
        return ControlFocusSurface(
            interactionSurface: interactionSurface,
            sessionReader: sessions,
            interactionActionRouter: actionRouter,
            terminalFocusChannel: terminalFocusChannel,
            sessionListOpenHandler: { [weak self] in
                self?.sessionListOpenCount += 1
            },
            track: { [jumps] event, properties in
                jumps?.record(event, properties)
            }
        )
    }

    private func recordSession(
        id: String,
        projectDir: String,
        terminalPid: Int?,
        shellPid: Int?,
        agentSource: AgentSource = .claudeCode
    ) {
        sessions.sessions.append(AgentSession(
            id: id,
            projectDir: projectDir,
            projectName: URL(fileURLWithPath: projectDir).lastPathComponent,
            agentSource: agentSource,
            status: .active,
            eventCount: 1,
            startedAt: Date(),
            lastEventAt: Date(),
            terminalPid: terminalPid,
            shellPid: shellPid
        ))
    }
}

@MainActor
private final class FocusSessionReader: ControlSessionReading {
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

/// Records `desktop_jumped_to_agent` and fails on any other event.
private final class JumpRecorder {
    private var jumps: [[String: Any]] = []

    func record(_ event: AnalyticsEvent, _ properties: [String: Any]) {
        XCTAssertEqual(event, .jumpedToAgent)
        jumps.append(properties)
    }

    /// Exactly one jump since the last check, with these values.
    func expectOne(
        surface: String,
        target: String,
        result: String,
        agent: String?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        defer { jumps.removeAll() }
        XCTAssertEqual(jumps.count, 1, "one jump, one event", file: file, line: line)
        guard let jump = jumps.first else { return }
        XCTAssertEqual(jump["surface"] as? String, surface, file: file, line: line)
        XCTAssertEqual(jump["target"] as? String, target, file: file, line: line)
        XCTAssertEqual(jump["result"] as? String, result, file: file, line: line)
        XCTAssertEqual(jump["agent"] as? String, agent, file: file, line: line)
    }
}

private struct TerminalFocusCall: Equatable {
    let terminalPid: Int?
    let shellPid: Int?
    let projectDir: String?
}

@MainActor
private final class FocusNativePromptTransport: ResponseTransport, NativePromptReleasing {
    let capabilities: Set<ResponseCapability> = [.openTerminal]
    nonisolated let isAlive = true

    var releaseCount = 0
    var cancelCount = 0

    nonisolated func releaseToNativePrompt() {
        Task { @MainActor in self.releaseCount += 1 }
    }

    nonisolated func sendDecision(_ decision: PermissionDecision) {}
    nonisolated func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {}
    nonisolated func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {}
    nonisolated func sendChoice(label: String?, text: String?) {}

    nonisolated func cancel() {
        Task { @MainActor in self.cancelCount += 1 }
    }

    nonisolated func onRemoteClose(_ handler: @escaping () -> Void) {}
}
