import XCTest
@testable import masko

@MainActor
final class AppStoreHotkeySyncCoordinatorTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!
    private var hotkeys: GlobalHotkeyManager!
    private var sessionSwitcher: SessionSwitcherStore!
    private var sessionReader: HotkeySyncSessionReader!
    private var phaseObserver: HotkeySyncPhaseObserver!
    private var runtimeSurface: HotkeySyncRuntimeSurface!
    private var dismissSessionSwitcherCount: Int!
    private var showSessionSwitcherCount: Int!
    private var repositionToastCount: Int!
    private var surfaceParticipantsChangedCount: Int!
    private var coordinator: AppStoreHotkeySyncCoordinator!

    override func setUp() {
        super.setUp()
        sandbox = TestSandbox()
        notifications = NotificationStore(storageDirectory: sandbox.directory)
        hotkeys = GlobalHotkeyManager()
        sessionSwitcher = SessionSwitcherStore()
        sessionReader = HotkeySyncSessionReader()
        phaseObserver = HotkeySyncPhaseObserver()
        runtimeSurface = HotkeySyncRuntimeSurface()
        dismissSessionSwitcherCount = 0
        showSessionSwitcherCount = 0
        repositionToastCount = 0
        surfaceParticipantsChangedCount = 0
        coordinator = makeCoordinator()
    }

    override func tearDown() {
        coordinator?.stop()
        notifications.stopTimers()
        coordinator = nil
        showSessionSwitcherCount = nil
        dismissSessionSwitcherCount = nil
        repositionToastCount = nil
        surfaceParticipantsChangedCount = nil
        runtimeSurface = nil
        phaseObserver = nil
        sessionReader = nil
        sessionSwitcher = nil
        hotkeys = nil
        notifications = nil
        sandbox.cleanup()
        sandbox = nil
        super.tearDown()
    }

    func testInstallWiresRouterAndSyncsInitialActiveSessionCount() {
        sessionReader.activeSessions = [
            makeSession(id: "one", lastEventAt: Date(timeIntervalSince1970: 1)),
            makeSession(id: "two", lastEventAt: Date(timeIntervalSince1970: 2))
        ]

        coordinator.install()

        XCTAssertEqual(hotkeys.activeSessionCount, 2)
        XCTAssertNotNil(hotkeys.onSessionSwitcherOpen)
        XCTAssertNotNil(phaseObserver.onPhasesChanged)
    }

    func testSessionPhaseChangeRefreshesRuntimeAndDismissesStaleSwitcher() {
        sessionReader.activeSessions = [
            makeSession(id: "one", lastEventAt: Date(timeIntervalSince1970: 1)),
            makeSession(id: "two", lastEventAt: Date(timeIntervalSince1970: 2))
        ]
        coordinator.install()
        hotkeys.onSessionSwitcherOpen?()
        XCTAssertTrue(sessionSwitcher.isActive)

        sessionReader.activeSessions = [
            makeSession(id: "one", lastEventAt: Date(timeIntervalSince1970: 3))
        ]
        phaseObserver.onPhasesChanged?()

        XCTAssertEqual(runtimeSurface.refreshCount, 1)
        XCTAssertEqual(hotkeys.activeSessionCount, 1)
        XCTAssertFalse(sessionSwitcher.isActive)
        XCTAssertEqual(dismissSessionSwitcherCount, 1)
    }

    func testPendingCountChangeInvalidatesSurfaceParticipationUntilStop() throws {
        coordinator.install()
        surfaceParticipantsChangedCount = 0

        _ = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))

        XCTAssertGreaterThan(surfaceParticipantsChangedCount, 0)
        XCTAssertEqual(repositionToastCount, 0)

        coordinator.stop()
        surfaceParticipantsChangedCount = 0
        repositionToastCount = 0
        _ = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(sessionId: "second"),
            transport: MockResponseTransport()
        ))

        XCTAssertEqual(surfaceParticipantsChangedCount, 0)
        XCTAssertEqual(repositionToastCount, 0)
        XCTAssertNil(phaseObserver.onPhasesChanged)
    }

    func testToastVisibilityChangeInvalidatesSurfaceAndRepositionsUntilStop() {
        coordinator.install()
        surfaceParticipantsChangedCount = 0

        notifications.controlNotificationChannel.showToast(title: "Done", duration: 60)

        XCTAssertGreaterThan(surfaceParticipantsChangedCount, 0)
        XCTAssertEqual(repositionToastCount, 1)

        coordinator.stop()
        let id = notifications.oldestToastId
        surfaceParticipantsChangedCount = 0
        repositionToastCount = 0
        if let id {
            notifications.controlNotificationChannel.dismissToast(id: id)
        }

        XCTAssertEqual(surfaceParticipantsChangedCount, 0)
        XCTAssertEqual(repositionToastCount, 0)
    }

    func testInstallIsIdempotentForPendingCountLifecycle() throws {
        coordinator.install()
        coordinator.install()
        surfaceParticipantsChangedCount = 0

        _ = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))

        XCTAssertGreaterThan(surfaceParticipantsChangedCount, 0)
        coordinator.stop()
        surfaceParticipantsChangedCount = 0
        _ = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(sessionId: "after-stop"),
            transport: MockResponseTransport()
        ))

        XCTAssertEqual(surfaceParticipantsChangedCount, 0)
    }

    private func makeCoordinator() -> AppStoreHotkeySyncCoordinator {
        let interactionSurface = ControlSurfaceTestFactory.interactionSurface(for: notifications)
        let terminalFocusChannel = TerminalFocusChannel(
            sessionReader: sessionReader,
            terminalFocusHandler: { _, _, _ in },
            sessionFocusHandler: { _ in },
            codexBridgeFocusHandler: { _ in false }
        )
        let actionRouter = InteractionActionRouter(
            resolver: notifications.controlResponseResolver,
            interactionReader: notifications,
            sessionReader: sessionReader,
            terminalFocusChannel: terminalFocusChannel
        )
        let focusSurface = ControlFocusSurface(
            interactionSurface: interactionSurface,
            sessionReader: sessionReader,
            interactionActionRouter: actionRouter,
            terminalFocusChannel: terminalFocusChannel,
            sessionListOpenHandler: {}
        )

        return AppStoreHotkeySyncCoordinator(
            hotkeyManager: hotkeys,
            sessionSwitcherStore: sessionSwitcher,
            sessionSurface: ControlSessionSurface(sessionReader: sessionReader),
            interactionSurface: interactionSurface,
            focusSurface: focusSurface,
            sessionPhases: phaseObserver,
            mascotRuntimeSurface: { [runtimeSurface] in runtimeSurface },
            callbacks: AppStoreHotkeySyncCoordinator.OverlayCallbacks(
                showExpandedRequest: {},
                showExpandedAsk: { _ in },
                showSessionSwitcher: { [weak self] in self?.showSessionSwitcherCount += 1 },
                updateSessionSwitcher: {},
                dismissSessionSwitcher: { [weak self] in self?.dismissSessionSwitcherCount += 1 },
                isExpandedInteractionActive: { false },
                repositionForToast: { [weak self] in self?.repositionToastCount += 1 },
                surfaceParticipantsChanged: { [weak self] in
                    self?.surfaceParticipantsChangedCount += 1
                }
            )
        )
    }

    private func makeSession(id: String, lastEventAt: Date) -> AgentSession {
        AgentSession(
            id: id,
            projectDir: "/tmp/\(id)",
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
private final class HotkeySyncPhaseObserver: AppStoreSessionPhaseObserving {
    var onPhasesChanged: (() -> Void)?
}

@MainActor
private final class HotkeySyncSessionReader: ControlSessionReading {
    var sessions: [AgentSession] {
        activeSessions
    }

    var activeSessions: [AgentSession] = []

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

@MainActor
private final class HotkeySyncRuntimeSurface: MascotOverlayRuntimeSurface {
    private(set) var refreshCount = 0

    func handleEventTrigger(_ trigger: MascotRuntimeEventTrigger) {}

    func setMascotInput(
        name: String,
        value: ConditionValue,
        loopExitMode: MascotBehaviorLoopExitMode,
        routingPolicy: MascotRoutingPolicy?,
        payload: MascotBehaviorPayload?,
        options: MascotOverlayInputOptions
    ) {}

    func refreshMascotInputSnapshot() {
        refreshCount += 1
    }

    func supportsMascotInput(_ name: String) -> Bool {
        false
    }
}
