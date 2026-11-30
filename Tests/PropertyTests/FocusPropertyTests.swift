import Foundation
import XCTest
@testable import masko

/// Rules of jumping to an agent's terminal, checked on generated sessions
/// and requests.
@MainActor
final class FocusPropertyTests: PropertySuite {
    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!
    private var sessions: FakeSessionReader!
    private var terminalCalls: [(terminalPid: Int?, shellPid: Int?, projectDir: String?)] = []
    private var sessionCalls: [String] = []
    private var listOpens = 0
    private var surface: ControlFocusSurface!

    override func setUp() async throws {
        sandbox = TestSandbox()
        notifications = NotificationStore(storageDirectory: sandbox.directory)
        sessions = FakeSessionReader()
        let channel = TerminalFocusChannel(
            sessionReader: sessions,
            terminalFocusHandler: { [weak self] terminalPid, shellPid, projectDir in
                self?.terminalCalls.append((terminalPid, shellPid, projectDir))
            },
            sessionFocusHandler: { [weak self] session in self?.sessionCalls.append(session.id) },
            codexBridgeFocusHandler: { _ in false }
        )
        let router = InteractionActionRouter(
            resolver: notifications.controlResponseResolver,
            interactionReader: notifications,
            sessionReader: sessions,
            terminalFocusChannel: channel
        )
        surface = ControlFocusSurface(
            interactionSurface: ControlSurfaceTestFactory.interactionSurface(for: notifications),
            sessionReader: sessions,
            interactionActionRouter: router,
            terminalFocusChannel: channel,
            sessionListOpenHandler: { [weak self] in self?.listOpens += 1 },
            track: { _, _ in }
        )
    }

    override func tearDown() async throws {
        notifications.stopTimers()
        surface = nil
        notifications = nil
        sandbox.cleanup()
    }

    private func reset() {
        terminalCalls = []
        sessionCalls = []
        listOpens = 0
    }

    private static func session(_ g: inout Gen, index: Int) -> AgentSession {
        let focusable = g.bool(0.7)
        return AgentSession(
            id: "focus-\(index)",
            projectDir: g.optional(0.8) { $0.path() },
            projectName: nil,
            agentSource: g.pick([.claudeCode, .codex, .kimiCode]),
            status: g.bool(0.7) ? .active : .ended,
            phase: g.pick([.idle, .running, .compacting]),
            eventCount: 1,
            startedAt: Date(),
            lastEventAt: Date(),
            terminalPid: focusable ? g.int(2...9_999) : nil
        )
    }

    // FOCUS-03 (masko-desktop focus history): jump to agent picked the oldest session and a stale terminal.
    func testJumpPicksNewestRunningThenNewestActiveThenNewestFocusable() {
        forAll(generate: { g in (0..<g.int(0...6)).map { Self.session(&g, index: $0) } }) { list in
            self.reset()
            self.sessions.sessions = list
            let result = self.surface.focusCurrentTarget(surface: .shortcut)
            let focusable = list.filter(ControlFocusSurface.canFocusSession)
            let expected = focusable.first { $0.status == .active && $0.phase == .running }
                ?? focusable.first { $0.status == .active }
                ?? focusable.first
            if let expected {
                try expectEqual(result, .recentSession, "result")
                try expectEqual(self.sessionCalls, [expected.id], "focused session among \(list.map { ($0.id, $0.status, $0.phase, $0.terminalPid ?? 0) })")
            } else {
                try expectEqual(result, .nothingToFocus, "result")
                try expect(self.sessionCalls.isEmpty && self.terminalCalls.isEmpty, "focused something without a target")
            }
        }
    }

    // FOCUS-04 (masko-desktop focus shortcut history): with no card on screen the shortcut opened the dashboard.
    func testWithoutACardTheShortcutGoesToATerminalOrDoesNothing() {
        forAll(generate: { g in (0..<g.int(0...6)).map { Self.session(&g, index: $0) } }) { list in
            self.reset()
            self.sessions.sessions = list
            _ = self.surface.focusCurrentTarget(surface: .shortcut)
            try expectEqual(self.listOpens, 0, "the shortcut opened a list instead of a terminal")
            let anyTarget = list.contains(where: ControlFocusSurface.canFocusSession)
            try expectEqual(self.sessionCalls.count + self.terminalCalls.count, anyTarget ? 1 : 0, "focus calls")
        }
    }

    // FOCUS-02 (masko-desktop focus history): focus used the event's cwd, so a `cd` sent it to the wrong tab.
    func testRequestFocusUsesTheSessionsFolderWhateverTheEventCwd() throws {
        forAll(runs: 40, generate: { g in
            (sessionDir: g.path(), eventCwd: g.path(), terminal: g.int(2...9_999), shell: g.optional { $0.int(2...9_999) })
        }) { input in
            self.reset()
            let id = "req-\(UUID().uuidString)"
            self.sessions.sessions = [AgentSession(
                id: id, projectDir: input.sessionDir, projectName: nil, status: .active,
                eventCount: 1, startedAt: Date(), lastEventAt: Date(), terminalPid: input.terminal
            )]
            let event = AgentEvent(
                hookEventName: "PermissionRequest", sessionId: id, cwd: input.eventCwd, toolName: "Bash",
                toolInput: ["command": AnyCodable("ls")], toolUseId: "tool-\(id)", source: "claude-code",
                terminalPid: input.terminal, shellPid: input.shell
            )
            guard let card = self.notifications.controlInteractionChannel.add(event: event, transport: MockResponseTransport()) else {
                throw PropertyFailure(message: "card not added")
            }
            _ = self.surface.focusRequest(interactionId: card, surface: .mascotCard)
            try expectEqual(self.terminalCalls.count, 1, "terminal focus calls")
            try expectEqual(self.terminalCalls.first?.projectDir, input.sessionDir, "folder")
        }
    }

    // FOCUS-07 (masko-desktop Codex fallback history): a terminal fallback transport stayed alive forever.
    nonisolated func testTerminalFallbackDiesOnceItsLifetimePassed() {
        forAll(generate: { g in
            (start: Double(g.int(0...2_000_000_000)), lifetime: Double(g.int(0...900)), later: Double(g.int(0...1_800)))
        }) { input in
            var now = Date(timeIntervalSince1970: input.start)
            let transport = TerminalFallbackTransport(
                event: AgentEvent(hookEventName: "PermissionRequest"),
                maxLifetime: input.lifetime,
                now: { now }
            )
            now = now.addingTimeInterval(input.later)
            try expectEqual(transport.isAlive, input.later < input.lifetime, "alive after \(input.later) s of \(input.lifetime) s")
            transport.cancel()
            try expect(!transport.isAlive, "alive after cancel")
        }
    }
}
