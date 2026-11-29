import XCTest
@testable import masko

@MainActor
final class ControlHotkeyRouterTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!
    private var sessions: SessionStore!
    private var hotkeys: GlobalHotkeyManager!
    private var sessionSwitcher: SessionSwitcherStore!
    private var focusedSessions: [String]!
    private var expandedRequestCount: Int!
    private var expandedAskIds: [UUID]!
    private var sessionSwitcherDismissCount: Int!
    private var expandedInteractionActive: Bool!
    private var activeSessions: [AgentSession]!
    private var sessionReader: HotkeySessionReader!
    private var router: ControlHotkeyRouter!

    override func setUp() {
        super.setUp()
        sandbox = TestSandbox()
        notifications = NotificationStore(storageDirectory: sandbox.directory)
        sessions = SessionStore()
        hotkeys = GlobalHotkeyManager()
        sessionSwitcher = SessionSwitcherStore()
        focusedSessions = []
        expandedRequestCount = 0
        expandedAskIds = []
        sessionSwitcherDismissCount = 0
        expandedInteractionActive = false
        activeSessions = []
        sessionReader = HotkeySessionReader(activeSessions: { [weak self] in self?.activeSessions ?? [] })

        let interactionSurface = ControlSurfaceTestFactory.interactionSurface(for: notifications)
        let terminalFocusChannel = TerminalFocusChannel(
            sessionReader: sessions,
            terminalFocusHandler: { _, _, _ in },
            sessionFocusHandler: { [weak self] session in
                self?.focusedSessions.append(session.id)
            },
            codexBridgeFocusHandler: { _ in false }
        )
        let actionRouter = InteractionActionRouter(
            resolver: notifications.controlResponseResolver,
            interactionReader: notifications,
            sessionReader: sessions,
            terminalFocusChannel: terminalFocusChannel
        )
        let focusSurface = ControlFocusSurface(
            interactionSurface: interactionSurface,
            sessionReader: sessions,
            interactionActionRouter: actionRouter,
            terminalFocusChannel: terminalFocusChannel,
            sessionListOpenHandler: {}
        )

        router = ControlHotkeyRouter(
            hotkeyManager: hotkeys,
            sessionSwitcherStore: sessionSwitcher,
            sessionSurface: ControlSessionSurface(sessionReader: sessionReader),
            interactionSurface: interactionSurface,
            focusSurface: focusSurface,
            callbacks: ControlHotkeyRouter.OverlayCallbacks(
                showExpandedRequest: { [weak self] in self?.expandedRequestCount += 1 },
                showExpandedAsk: { [weak self] id in self?.expandedAskIds.append(id) },
                showSessionSwitcher: {},
                updateSessionSwitcher: {},
                dismissSessionSwitcher: { [weak self] in self?.sessionSwitcherDismissCount += 1 },
                isExpandedInteractionActive: { [weak self] in self?.expandedInteractionActive ?? false }
            )
        )
        router.wire()
    }

    override func tearDown() {
        notifications.stopTimers()
        sandbox.cleanup()
        router = nil
        sessionReader = nil
        activeSessions = nil
        sessionSwitcherDismissCount = nil
        expandedInteractionActive = nil
        expandedAskIds = nil
        expandedRequestCount = nil
        focusedSessions = nil
        sessionSwitcher = nil
        hotkeys = nil
        sessions = nil
        notifications = nil
        sandbox = nil
        super.tearDown()
    }

    func testToastSurfaceConfirmDismissesOldestToast() {
        notifications.controlNotificationChannel.showToast(title: "Done", duration: 60)

        router.handleToastCommand(.confirm)

        XCTAssertTrue(notifications.orderedToasts.isEmpty)
    }

    func testDismissOnRequestDeniesOverlayCapablePermission() async throws {
        let transport = MockResponseTransport()
        _ = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: transport
        ))
        router.handleInteractionCommand(.exit)
        await Task.yield()

        XCTAssertEqual(transport.decisionCalls, [.deny])
    }

    func testDismissOnExpandedRequestOnlyTogglesExpandedPanel() {
        expandedInteractionActive = true
        router.handleInteractionCommand(.exit)

        XCTAssertEqual(expandedRequestCount, 1)
    }

    func testCollapseClosesExpandedPanelAndTogglesTopRequestCollapse() throws {
        let id = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))
        expandedInteractionActive = true
        router.handleInteractionCommand(.collapse)

        XCTAssertEqual(expandedRequestCount, 1)
        XCTAssertTrue(notifications.collapsed.contains(id))
    }

    func testExpandChoosesActiveRequestBeforePluginAsk() throws {
        _ = try XCTUnwrap(notifications.controlInteractionChannel.addAsk(
            pluginId: "test.plugin",
            title: "Pick",
            options: [AskOption(label: "A", description: nil)],
            transport: MockResponseTransport()
        ))
        _ = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))

        router.handleInteractionCommand(.expand)

        XCTAssertEqual(expandedRequestCount, 1)
        XCTAssertTrue(expandedAskIds.isEmpty)
    }

    func testExpandChoosesPluginAskWhenNoActiveRequest() throws {
        let id = try XCTUnwrap(notifications.controlInteractionChannel.addAsk(
            pluginId: "test.plugin",
            title: "Pick",
            options: [AskOption(label: "A", description: nil)],
            transport: MockResponseTransport()
        ))

        router.handleInteractionCommand(.expand)

        XCTAssertEqual(expandedAskIds, [id])
        XCTAssertEqual(expandedRequestCount, 0)
    }

    func testSessionSwitcherConfirmFocusesSelectedSessionAndDismissesSwitcher() {
        let first = makeSession(id: "one", lastEventAt: Date(timeIntervalSince1970: 1))
        let second = makeSession(id: "two", lastEventAt: Date(timeIntervalSince1970: 2))
        activeSessions = [first, second]
        sessions.recordSessionEvent(AgentSessionEvent(
            sessionId: "two",
            kind: .started,
            projectDir: "/tmp/two",
            source: .claudeCode,
            terminalPid: 123
        ))

        hotkeys.onSessionSwitcherOpen?()
        router.handleSessionSwitcherCommand(.confirm)

        XCTAssertEqual(focusedSessions, ["two"])
        XCTAssertEqual(sessionSwitcherDismissCount, 1)
        XCTAssertFalse(sessionSwitcher.isActive)
    }

    private func makeSession(id: String, lastEventAt: Date) -> AgentSession {
        AgentSession(
            id: id,
            projectDir: nil,
            projectName: id,
            status: .active,
            phase: .running,
            eventCount: 1,
            startedAt: Date(timeIntervalSince1970: 0),
            lastEventAt: lastEventAt,
            terminalPid: 123
        )
    }
}

@MainActor
private final class HotkeySessionReader: ControlSessionReading {
    private let activeSessionsProvider: () -> [AgentSession]

    init(activeSessions: @escaping () -> [AgentSession]) {
        self.activeSessionsProvider = activeSessions
    }

    var sessions: [AgentSession] {
        activeSessions
    }

    var activeSessions: [AgentSession] {
        activeSessionsProvider()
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
