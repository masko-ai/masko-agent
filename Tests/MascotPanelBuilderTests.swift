import AppKit
import XCTest
@testable import masko

@MainActor
final class MascotPanelBuilderTests: XCTestCase {
    private var launchedPhysics: [PhysicsEngine] = []
    private var launchedPanelSets: [MascotOverlayPanelSet] = []
    private var launchedRuntimes: [MascotPlayerRuntime] = []

    override func tearDown() {
        launchedRuntimes.forEach { $0.tearDown() }
        launchedRuntimes = []
        launchedPhysics.forEach { $0.stop() }
        launchedPanelSets.forEach { $0.close() }
        launchedPhysics = []
        launchedPanelSets = []
        super.tearDown()
    }

    func testBuildCreatesRuntimePanels() throws {
        let fixture = makeFixture()
        let context = makeContext()

        let launch = fixture.coordinator.build(
            request: makeRequest(),
            context: context,
            currentMascotSize: { 160 },
            onPositionChanged: { fixture.positions.append($0) },
            activationId: UUID(),
            inputs: fixture.inputs(
                resizeState: makeResizeState(),
                displayState: makeDisplayState(),
                controlContext: fixture.controlContext()
            )
        )
        launchedPhysics.append(launch.physicsEngine)
        launchedRuntimes.append(launch.runtime)
        launchedPanelSets.append(launch.panelSet)

        let mascotPanel = try XCTUnwrap(launch.panelSet.mascotPanel)
        let permissionPanel = try XCTUnwrap(launch.panelSet.permissionPanel)
        let overlayHostPanel = try XCTUnwrap(launch.panelSet.overlayHostPanel)

        XCTAssertTrue(launch.observerPanel === mascotPanel)
        XCTAssertEqual(mascotPanel.frame, NSRect(x: 30, y: 40, width: 160, height: 160))
        XCTAssertEqual(mascotPanel.alphaValue, 0.5, accuracy: 0.001)
        XCTAssertFalse(permissionPanel.isMovableByWindowBackground)
        XCTAssertFalse(overlayHostPanel.isMovableByWindowBackground)
        XCTAssertTrue(mascotPanel.childWindows?.contains(permissionPanel) == true)
        XCTAssertTrue(mascotPanel.childWindows?.contains(overlayHostPanel) == true)
        XCTAssertEqual(launch.runtime.prepared.config.name, "Panel Launch")

        launch.physicsEngine.onPositionChanged?(CGPoint(x: 44, y: 55))
        XCTAssertEqual(fixture.positions, [CGPoint(x: 44, y: 55)])
    }

    func testBuildWiresMascotInteractionsAndPermissionLifecycleBeforeDelegation() {
        let fixture = makeFixture()

        let launch = fixture.coordinator.build(
            request: makeRequest(),
            context: makeContext(),
            currentMascotSize: { 160 },
            onPositionChanged: { _ in },
            activationId: UUID(),
            inputs: fixture.inputs(
                resizeState: makeResizeState(),
                displayState: makeDisplayState(),
                controlContext: fixture.controlContext()
            )
        )
        launchedPhysics.append(launch.physicsEngine)
        launchedRuntimes.append(launch.runtime)
        launchedPanelSets.append(launch.panelSet)

        XCTAssertEqual(fixture.events.values, [
            "delegate:1",
            "wireMascotPanel",
            "replacePermissionHandlers",
            "delegate:2",
            "delegate:3",
            // The shared mascot overlay host is installed last, centered on the mascot.
        ])
    }

    func testOverlayHostHitTestCapturesStatsAndTheMenuRing() throws {
        let fixture = makeFixture()
        let overlayStore = MascotOverlayStore()
        let controlContext = fixture.controlContext(overlayStore: overlayStore)
        let resizeState = makeResizeState()
        let displayState = makeDisplayState()

        let launch = fixture.coordinator.build(
            request: makeRequest(),
            context: makeContext(),
            currentMascotSize: { 160 },
            onPositionChanged: { _ in },
            activationId: UUID(),
            inputs: fixture.inputs(
                resizeState: resizeState,
                displayState: displayState,
                controlContext: controlContext
            )
        )
        launchedPhysics.append(launch.physicsEngine)
        launchedRuntimes.append(launch.runtime)
        launchedPanelSets.append(launch.panelSet)

        let overlayHostPanel = try XCTUnwrap(launch.panelSet.overlayHostPanel)
        let solidHitTest = try XCTUnwrap(overlayHostPanel.solidHitTest)
        let hostSize = try XCTUnwrap(overlayHostPanel.contentView?.bounds.size)
        let mascotSide = hostSize.width
            - MascotOverlayGeometry.ringGap * 2
            - MascotOverlayGeometry.labelHeadroom * 2

        XCTAssertFalse(solidHitTest(CGPoint(x: hostSize.width / 2, y: hostSize.height / 2)))
        let statsRect = MascotOverlayGeometry.statsFrame(hostSize: hostSize, mascotSide: mascotSide)
        controlContext.surfaceDecisionStore.apply([
            MaskoSurfaceParticipantDecision(
                participant: MaskoSurfaceParticipant(
                    id: MascotOverlayDisplayState.statsSurfaceDefinition.id,
                    frame: statsRect,
                    priority: 70,
                    archetype: .hud,
                    mode: .background
                ),
                isVisible: true,
                visibilityReason: nil,
                blockerId: nil
            )
        ])
        XCTAssertTrue(solidHitTest(CGPoint(x: statsRect.midX, y: statsRect.midY)))

        displayState.setStatsVisible(false)
        XCTAssertFalse(solidHitTest(CGPoint(x: statsRect.midX, y: statsRect.midY)))
        displayState.setStatsVisible(true)
        displayState.fadeOutStatsForAutoHide()
        displayState.orderOutStatsForAutoHide()
        XCTAssertFalse(solidHitTest(CGPoint(x: statsRect.midX, y: statsRect.midY)))
        displayState.resetStatsAutoHide()

        overlayStore.presentHost(
            MascotOverlay(participantID: AppMenuStore.surfaceDefinition.id),
            participation: MaskoSurfaceParticipation(
                definition: AppMenuStore.surfaceDefinition,
                attention: MaskoSurfaceAttention(mode: .exclusive, priority: 82)
            )
        )
        let surfaceFrame = NSRect(x: 0, y: 0, width: 100, height: 100)
        let decisions = MaskoSurfaceArbiter.resolve([
            MaskoSurfaceParticipant(
                id: MascotOverlayDisplayState.statsSurfaceDefinition.id,
                frame: surfaceFrame,
                priority: 70,
                archetype: .hud,
                mode: .background
            ),
            MaskoSurfaceParticipant(
                id: AppMenuStore.surfaceDefinition.id,
                frame: surfaceFrame,
                priority: 82,
                archetype: AppMenuStore.surfaceDefinition.archetype,
                mode: .exclusive
            ),
        ])
        overlayStore.applySurfaceDecisions(decisions)
        controlContext.surfaceDecisionStore.apply(decisions)

        // A point on the menu ring, outside the mascot.
        let ringPoint = CGPoint(x: 20, y: hostSize.height / 2)
        XCTAssertTrue(solidHitTest(ringPoint))
        XCTAssertTrue(solidHitTest(CGPoint(x: statsRect.midX, y: statsRect.midY)))
        XCTAssertFalse(solidHitTest(CGPoint(x: hostSize.width / 2, y: hostSize.height / 2)))
    }

    func testStatsScreenFrameProjectsTheMeasuredHostContentExactly() {
        let mascotFrame = NSRect(x: 500, y: 240, width: 300, height: 300)
        let hostFrame = MascotOverlayGeometry.hostFrame(mascotFrame: mascotFrame)

        let statsFrame = MascotOverlayGeometry.statsScreenFrame(
            hostFrame: hostFrame,
            statsHeight: 46
        )

        XCTAssertEqual(statsFrame.width, MascotOverlayGeometry.statsWidth)
        XCTAssertEqual(statsFrame.height, 46)
        XCTAssertEqual(statsFrame.midX, mascotFrame.midX)
        XCTAssertEqual(
            statsFrame.minY,
            mascotFrame.maxY + MascotOverlayGeometry.statsVerticalGap
        )
    }

    func testRebuildReusesExistingPanelsAndPreservesMascotFrame() throws {
        let fixture = makeFixture()
        let initialLaunch = fixture.coordinator.build(
            request: makeRequest(name: "Initial"),
            context: makeContext(),
            currentMascotSize: { 160 },
            onPositionChanged: { _ in },
            activationId: UUID(),
            inputs: fixture.inputs(
                resizeState: makeResizeState(),
                displayState: makeDisplayState(),
                controlContext: fixture.controlContext()
            )
        )
        launchedPhysics.append(initialLaunch.physicsEngine)
        launchedRuntimes.append(initialLaunch.runtime)
        launchedPanelSets.append(initialLaunch.panelSet)
        fixture.events.removeAll()

        let mascotPanel = try XCTUnwrap(initialLaunch.panelSet.mascotPanel)
        let permissionPanel = try XCTUnwrap(initialLaunch.panelSet.permissionPanel)
        let overlayHostPanel = try XCTUnwrap(initialLaunch.panelSet.overlayHostPanel)
        let originalMascotFrame = mascotPanel.frame
        let rebuiltLaunch = fixture.coordinator.rebuild(
            in: initialLaunch.panelSet,
            request: makeRequest(name: "Replacement"),
            context: makeContext(),
            currentMascotSize: { 160 },
            onPositionChanged: { fixture.positions.append($0) },
            activationId: UUID(),
            inputs: fixture.inputs(
                resizeState: makeResizeState(),
                displayState: makeDisplayState(),
                controlContext: fixture.controlContext()
            )
        )
        launchedPhysics.append(rebuiltLaunch.physicsEngine)
        launchedRuntimes.append(rebuiltLaunch.runtime)

        XCTAssertTrue(rebuiltLaunch.panelSet === initialLaunch.panelSet)
        XCTAssertTrue(rebuiltLaunch.observerPanel === mascotPanel)
        XCTAssertTrue(rebuiltLaunch.panelSet.mascotPanel === mascotPanel)
        XCTAssertTrue(rebuiltLaunch.panelSet.permissionPanel === permissionPanel)
        XCTAssertTrue(rebuiltLaunch.panelSet.overlayHostPanel === overlayHostPanel)
        XCTAssertEqual(mascotPanel.frame, originalMascotFrame)
        XCTAssertEqual(rebuiltLaunch.runtime.prepared.config.name, "Replacement")
        XCTAssertEqual(fixture.events.values, [
            "wireMascotPanel",
            "replacePermissionHandlers",
        ])

        rebuiltLaunch.physicsEngine.onPositionChanged?(CGPoint(x: 77, y: 88))
        XCTAssertEqual(fixture.positions, [CGPoint(x: 77, y: 88)])
    }

    private func makeFixture() -> LaunchFixture {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = NotificationStore(storageDirectory: tempDir)
        let sessions = SessionStore()
        let control = NotificationControlComposition(notificationStore: store, sessionStore: sessions)
        let permissionHUDHost = PermissionHUDHostSpy()
        let permissionInputSurface = PermissionInputSurfaceSpy()
        let permissionLifecycleHost = PermissionLifecycleHostSpy()
        var panelCounter = 0
        let events = EventRecorder()
        let panelInstaller = MascotOverlayPanelInstallCoordinator(
            makePanel: { rect in
                panelCounter += 1
                let panel = OverlayPanel(contentRect: rect)
                panel.identifier = NSUserInterfaceItemIdentifier("panel-\(panelCounter)")
                return panel
            },
            delegateWindow: { panel in
                events.append("delegate:\(panel.identifier?.rawValue.dropFirst(6) ?? "?")")
            }
        )
        let panelInteractionCoordinator = MascotOverlayPanelInteractionCoordinator(
            openQuickActions: { _ in },
            installOriginProvider: { _ in events.append("wireMascotPanel") },
            beginMovementDrag: {},
            notifyDragBegan: {},
            endMovementDrag: { _, _ in },
            notifyDragEnded: { _ in .place }
        )
        let permissionLifecycleCoordinator = PermissionLifecycleCoordinatorSpy.make(
            host: permissionLifecycleHost,
            surface: permissionInputSurface,
            events: events
        )

        return LaunchFixture(
            coordinator: MascotPanelBuilder(),
            control: control,
            panelInstaller: panelInstaller,
            hudLayout: MascotHUDLayout(host: permissionHUDHost),
            panelInteractionCoordinator: panelInteractionCoordinator,
            permissionLifecycleCoordinator: permissionLifecycleCoordinator,
            events: events
        )
    }

    private func makeContext() -> MascotOverlayConstructionContext {
        MascotOverlayConstructionContext(
            saved: MascotOverlayConstructionSpec.SavedPreferences(
                sidePixels: 160,
                savedOrigin: CGPoint(x: 30, y: 40),
                savedOpacity: 0.5,
                hasSavedOrigin: true
            ),
            screenFrame: NSRect(x: 0, y: 0, width: 1000, height: 800)
        )
    }

    /// A player request for a release built from the test config.
    private func makeRequest(name: String = "Panel Launch") -> MascotRuntimeRequest {
        let config = makeConfig(name: name)
        var document = MascotDeliveryDocument.wrapping(config)
        document.applyMacUpgrades()
        let prepared = MascotPlayableDelivery(
            config: config,
            document: document,
            source: nil,
            mascotKey: "config:\(name)"
        ).prepared()
        return .player(prepared, MascotPlayerOverlayModel(), reusesContent: false)
    }

    private func makeConfig(name: String) -> MaskoAnimationConfig {
        MaskoAnimationConfig(
            version: "1.0",
            name: name,
            initialNode: "idle",
            autoPlay: true,
            nodes: [
                MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil),
            ],
            edges: [
                MaskoAnimationEdge(
                    id: "idle-loop",
                    source: "idle",
                    target: "idle",
                    isLoop: true,
                    duration: 1,
                    conditions: nil,
                    conditionGroups: nil,
                    videos: MaskoAnimationVideos(webm: nil, hevc: nil),
                    priority: nil,
                    speed: nil,
                    sound: nil,
                    movement: nil
                ),
            ],
            inputs: [
                MaskoAnimationInput(
                    name: "behavior::working",
                    type: "boolean",
                    defaultValue: .bool(false),
                    system: nil
                ),
            ],
            physics: nil
        )
    }


    private func makeResizeState() -> MascotOverlayResizeState {
        let defaults = UserDefaults(suiteName: "MascotPanelBuilderTests-\(UUID().uuidString)")!
        return MascotOverlayResizeState(preferences: MascotOverlayPreferences(defaults: defaults))
    }

    private func makeDisplayState() -> MascotOverlayDisplayState {
        let defaults = UserDefaults(suiteName: "MascotPanelBuilderTests-\(UUID().uuidString)")!
        return MascotOverlayDisplayState(preferences: MascotOverlayPreferences(defaults: defaults))
    }
}

@MainActor
private final class LaunchFixture {
    let coordinator: MascotPanelBuilder
    let control: NotificationControlComposition
    let panelInstaller: MascotOverlayPanelInstallCoordinator
    let hudLayout: MascotHUDLayout
    let panelInteractionCoordinator: MascotOverlayPanelInteractionCoordinator
    let permissionLifecycleCoordinator: MascotPermissionPanelLifecycleCoordinator
    let events: EventRecorder
    var positions: [CGPoint] = []

    init(
        coordinator: MascotPanelBuilder,
        control: NotificationControlComposition,
        panelInstaller: MascotOverlayPanelInstallCoordinator,
        hudLayout: MascotHUDLayout,
        panelInteractionCoordinator: MascotOverlayPanelInteractionCoordinator,
        permissionLifecycleCoordinator: MascotPermissionPanelLifecycleCoordinator,
        events: EventRecorder
    ) {
        self.coordinator = coordinator
        self.control = control
        self.panelInstaller = panelInstaller
        self.hudLayout = hudLayout
        self.panelInteractionCoordinator = panelInteractionCoordinator
        self.permissionLifecycleCoordinator = permissionLifecycleCoordinator
        self.events = events
    }

    func inputs(
        resizeState: MascotOverlayResizeState,
        displayState: MascotOverlayDisplayState,
        controlContext: OverlayControlContext
    ) -> MascotPanelBuildInputs {
        MascotPanelBuildInputs(
            resizeState: resizeState,
            displayState: displayState,
            controlContext: controlContext,
            panelInstallCoordinator: panelInstaller,
            hudLayout: hudLayout,
            panelInteractionCoordinator: panelInteractionCoordinator,
            permissionPanelLifecycleCoordinator: permissionLifecycleCoordinator
        )
    }

    func controlContext(
        mascotInputBus: (any MascotInputBus)? = nil,
        overlayStore: MascotOverlayStore = MascotOverlayStore()
    ) -> OverlayControlContext {
        return OverlayControlContext(
            controlSessionSurface: control.sessionSurface,
            controlInteractionSurface: control.interactionSurface,
            agentStatsChannel: control.agentStatsChannel,
            controlFocusSurface: control.focusSurface(sessionListOpenHandler: {}),
            hotkeyManager: GlobalHotkeyManager(),
            sessionSwitcherStore: SessionSwitcherStore(),
            overlayStore: overlayStore,
            mascotInputBus: mascotInputBus ?? NoopMascotInputBus(),
            interactionObserver: nil
        )
    }
}

@MainActor
private final class EventRecorder {
    private(set) var values: [String] = []

    func append(_ value: String) {
        values.append(value)
    }

    func removeAll() {
        values.removeAll()
    }
}

@MainActor
private final class PermissionHUDHostSpy: MascotHUDLayoutHost {
    var mascotFrameForHUD: NSRect?
    var statsFrameForPermissionHUD: NSRect?
    var hasMascotPermissionPanelForHUD = true
    var isExpandedPresentationActiveForPermissionHUD = false
    var permissionScreenFrameForHUD: NSRect = .zero
    func setMascotFrameForHUD(_ frame: NSRect, animated: Bool) {}
    func setPermissionPanelFrameForHUD(_ frame: NSRect) {}
    func syncMascotRuntimeAfterResize(side: CGFloat, origin: CGPoint) {}
    func syncMascotDebugInsetsAfterResize() {}
}

@MainActor
private final class PermissionInputSurfaceSpy: MascotPermissionInputSurface {
    var events: EventRecorder?

    func onActiveRequestsChanged(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token {
        events?.append("replacePermissionHandlers")
        return UUID()
    }

    func onRequestTextInputFocus(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token {
        return UUID()
    }

    func removeLifecycleHandler(_ token: ControlInteractionLifecycleEvents.Token) {}
}

@MainActor
private final class PermissionLifecycleHostSpy: MascotPermissionPanelLifecycleHost {
    var permissionPanelForLifecycle: NSPanel?
    var activeRequestIDsForLifecycle: Set<UUID> = []

    func focusPermissionPanelForLifecycle(_ panel: NSPanel) {}
    func schedulePermissionPanelLifecycleReposition() {}
    func dismissResolvedExpandedRequestForLifecycle(activeRequestIds: Set<UUID>) {}
}

@MainActor
private enum PermissionLifecycleCoordinatorSpy {
    static func make(
        host: PermissionLifecycleHostSpy,
        surface: PermissionInputSurfaceSpy,
        events: EventRecorder
    ) -> MascotPermissionPanelLifecycleCoordinator {
        surface.events = events
        let inputCoordinator = MascotPermissionInputCoordinator(surface: surface)
        return MascotPermissionPanelLifecycleCoordinator(
            host: host,
            inputCoordinator: inputCoordinator,
            scheduleActiveRequestChange: { action in action() }
        )
    }
}
