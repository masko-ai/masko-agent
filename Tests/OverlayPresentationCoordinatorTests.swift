import XCTest
@testable import masko

@MainActor
final class OverlayPresentationCoordinatorTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!
    private var hotkeys: GlobalHotkeyManager!
    private var sessionReader: OverlayPresentationSessionReader!
    private var host: OverlayPresentationHostSpy!
    private var scheduler: OverlayPresentationDelayedSchedulerSpy!
    private var rehostingStore: MaskoSurfaceRehostingStore!
    private var coordinator: OverlayPresentationCoordinator!

    override func setUp() {
        super.setUp()
        sandbox = TestSandbox()
        notifications = NotificationStore(storageDirectory: sandbox.directory)
        hotkeys = GlobalHotkeyManager()
        sessionReader = OverlayPresentationSessionReader()
        host = OverlayPresentationHostSpy()
        scheduler = OverlayPresentationDelayedSchedulerSpy()
        rehostingStore = MaskoSurfaceRehostingStore()
        coordinator = makeCoordinator()
    }

    override func tearDown() {
        coordinator.dismissExpandedRequest()
        notifications.stopTimers()
        coordinator = nil
        scheduler = nil
        rehostingStore = nil
        host = nil
        sessionReader = nil
        hotkeys = nil
        notifications = nil
        sandbox.cleanup()
        sandbox = nil
        super.tearDown()
    }

    func testSessionSwitcherAndToastPresentationRouteThroughHost() {
        coordinator.showSessionSwitcher()
        coordinator.updateSessionSwitcher()
        coordinator.dismissSessionSwitcher()
        coordinator.repositionForToast()

        XCTAssertEqual(host.permissionFrontCount, 2)
        XCTAssertEqual(scheduler.delays, [0.05, 0.2, 0, 0.05, 0.2, 0.1, 0.3])
        XCTAssertEqual(host.repositionCount, 0)

        scheduler.runAll()

        XCTAssertEqual(host.repositionCount, 7)
    }

    func testExpandedPermissionOwnsPanelPresentationState() throws {
        _ = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))

        coordinator.showExpandedPermission()

        XCTAssertTrue(coordinator.isExpandedInteractionActive)
        XCTAssertNotNil(coordinator.expandedPanel)
        XCTAssertTrue(rehostingStore.contains(ControlInteractionSurface.interactionSurfaceDefinition.id))
        XCTAssertEqual(host.participationChangeCount, 1)
        XCTAssertEqual(host.delegateCount, 1)
        XCTAssertEqual(coordinator.expandedPanel?.frame, NSRect(x: 120, y: 75, width: 560, height: 450))

        coordinator.dismissExpandedRequest()

        XCTAssertFalse(coordinator.isExpandedInteractionActive)
        XCTAssertFalse(rehostingStore.contains(ControlInteractionSurface.interactionSurfaceDefinition.id))
        XCTAssertEqual(host.participationChangeCount, 2)
    }

    func testExpandedPermissionTogglesWhenAlreadyOpen() throws {
        _ = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))

        coordinator.showExpandedPermission()
        coordinator.showExpandedPermission()

        XCTAssertFalse(coordinator.isExpandedInteractionActive)
        XCTAssertEqual(host.participationChangeCount, 2)
    }

    func testExpandedAskUsesSamePresentationState() throws {
        let askId = try XCTUnwrap(notifications.controlInteractionChannel.addAsk(
            pluginId: "test.plugin",
            title: "Pick",
            options: [AskOption(label: "Yes", description: nil)],
            transport: MockResponseTransport()
        ))

        coordinator.showExpandedAsk(id: askId)

        XCTAssertTrue(coordinator.isExpandedInteractionActive)
        XCTAssertTrue(rehostingStore.contains(ControlInteractionSurface.interactionSurfaceDefinition.id))
        XCTAssertEqual(host.participationChangeCount, 1)
        XCTAssertEqual(host.delegateCount, 1)
    }

    func testExpandedPermissionNoOpsWhenNoVisibleRequestExists() {
        coordinator.showExpandedPermission()

        XCTAssertFalse(coordinator.isExpandedInteractionActive)
        XCTAssertNil(coordinator.expandedPanel)
        XCTAssertEqual(host.participationChangeCount, 0)
        XCTAssertEqual(host.delegateCount, 0)
    }

    func testExpandedAskNoOpsForMissingAskId() {
        coordinator.showExpandedAsk(id: UUID())

        XCTAssertFalse(coordinator.isExpandedInteractionActive)
        XCTAssertNil(coordinator.expandedPanel)
        XCTAssertEqual(host.participationChangeCount, 0)
        XCTAssertEqual(host.delegateCount, 0)
    }

    func testPendingResolutionCheckDoesNotDismissExpandedAsk() throws {
        let askId = try XCTUnwrap(notifications.controlInteractionChannel.addAsk(
            pluginId: "test.plugin",
            title: "Pick",
            options: [AskOption(label: "Yes", description: nil)],
            transport: MockResponseTransport()
        ))
        coordinator.showExpandedAsk(id: askId)

        coordinator.dismissIfExpandedRequestResolved(activeRequestIds: [])

        XCTAssertTrue(coordinator.isExpandedInteractionActive)
    }

    func testDismissIfExpandedRequestResolvedClosesOnlyMissingRequest() throws {
        let requestId = try XCTUnwrap(notifications.controlInteractionChannel.add(
            event: EventFactory.makePermission(),
            transport: MockResponseTransport()
        ))
        coordinator.showExpandedPermission()

        coordinator.dismissIfExpandedRequestResolved(activeRequestIds: [requestId])
        XCTAssertTrue(coordinator.isExpandedInteractionActive)

        coordinator.dismissIfExpandedRequestResolved(activeRequestIds: [])

        XCTAssertFalse(coordinator.isExpandedInteractionActive)
        XCTAssertEqual(host.participationChangeCount, 2)
    }

    private func makeCoordinator() -> OverlayPresentationCoordinator {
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
        let sessionSurface = ControlSessionSurface(sessionReader: sessionReader)
        let agentStatsChannel = ControlSurfaceTestFactory.agentStatsChannel()

        return OverlayPresentationCoordinator(
            controlContext: OverlayControlContext(
                controlSessionSurface: sessionSurface,
                controlInteractionSurface: interactionSurface,
                agentStatsChannel: agentStatsChannel,
                controlFocusSurface: focusSurface,
                hotkeyManager: hotkeys,
                sessionSwitcherStore: SessionSwitcherStore(),
                surfaceRehostingStore: rehostingStore,
                mascotInputBus: NoopMascotInputBus(),
                interactionObserver: nil
            ),
            host: host,
            expandedPresenter: OverlayExpandedRequestPresenter(),
            delayedScheduler: scheduler.schedule
        )
    }
}

@MainActor
private final class OverlayPresentationHostSpy: OverlayPresentationCoordinatorHost {
    var presentationHostVisibleFrame = NSRect(x: 0, y: 0, width: 800, height: 600)
    private(set) var participationChangeCount = 0
    private(set) var permissionFrontCount = 0
    private(set) var repositionCount = 0
    private(set) var delegateCount = 0

    func orderPresentationPermissionPanelFront() {
        permissionFrontCount += 1
    }

    func repositionPresentationHUD() {
        repositionCount += 1
    }

    func surfaceParticipationChanged() {
        participationChangeCount += 1
    }

    func delegatePresentationWindow(_ panel: NSPanel) {
        delegateCount += 1
    }
}

@MainActor
private final class OverlayPresentationDelayedSchedulerSpy {
    private(set) var delays: [TimeInterval] = []
    private var actions: [@MainActor () -> Void] = []

    func schedule(delay: TimeInterval, action: @escaping @MainActor () -> Void) {
        delays.append(delay)
        actions.append(action)
    }

    func runAll() {
        let pending = actions
        actions.removeAll()
        pending.forEach { $0() }
    }
}

@MainActor
private final class OverlayPresentationSessionReader: ControlSessionReading {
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
