import AppKit
import MaskoPlayer
import XCTest
@testable import masko

/// The player's launch: a refused release is recorded without a second
/// engine, the release already playing keeps playing, and a new release of
/// the mascot on the desk swaps in place without a card.
@MainActor
final class MascotLauncherPlayerTests: XCTestCase {
    private var sandboxes: [TestSandbox] = []
    private var notifications: [NotificationStore] = []
    private var panels: [OverlayPanel] = []

    override func tearDown() {
        panels.forEach { $0.close() }
        notifications.forEach { $0.stopTimers() }
        sandboxes.forEach { $0.cleanup() }
        panels = []
        notifications = []
        sandboxes = []
        super.tearDown()
    }

    func testARefusedReleaseClosesTheCardWithoutAnotherEngine() async throws {
        let fixture = makeFixture()

        fixture.launcher.launchPersistent(try config(release: "rel-1"))
        await waitFor("commit:player", in: fixture)
        XCTAssertEqual(VideoPreparationActivityCenter.shared.activationName, "Walker")
        fixture.builder.lastPlayer?.emit(.error(code: "unknown_condition_key", detail: "edge sip: operator, not op"))

        XCTAssertEqual(fixture.events, [
            "prepare",
            "deliver:Walker",
            "build:player:Walker",
            "commit:player",
            "didCommit:Walker"
        ], "no rebuild and no second commit after the refusal")
        XCTAssertTrue(fixture.builder.lastRuntime?.isFailedStart == true)
        XCTAssertNil(VideoPreparationActivityCenter.shared.activationName, "the starting card closes")
    }

    func testDisabledOverlayDoesNotLaunch() async throws {
        let fixture = makeFixture(isEnabled: false)

        fixture.launcher.launchPersistent(try config(release: "rel-1"))
        try? await Task.sleep(nanoseconds: 20_000_000)

        XCTAssertEqual(fixture.events, [])
    }

    func testALaunchDoesNotCommitWhenTheOverlayIsDisabledWhileItPrepares() async throws {
        let fixture = makeFixture()
        fixture.onDeliver = { fixture.surface.isEnabled = false }

        fixture.launcher.launchPersistent(try config(release: "rel-1"))
        await waitFor("deliver:Walker", in: fixture)
        try? await Task.sleep(nanoseconds: 20_000_000)

        XCTAssertEqual(fixture.events, ["prepare", "deliver:Walker"])
    }

    func testTheReleaseAlreadyPlayingKeepsPlaying() async throws {
        let fixture = makeFixture()
        fixture.launcher.launchPersistent(try config(release: "rel-1"))
        await waitFor("commit:player", in: fixture)
        fixture.surface.current = fixture.builder.lastRuntime
        fixture.builder.lastPlayer?.emit(.clip(clip: "idle-loop", kind: .pose, rate: 1))
        let before = fixture.events

        // The library check every 30 minutes.
        fixture.launcher.launchPersistent(try config(release: "rel-1"))
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(fixture.events, before, "no rebuild, no card, no commit")
    }

    func testANewReleaseOfTheMascotOnTheDeskSwapsInPlaceWithoutACard() async throws {
        let fixture = makeFixture()
        fixture.launcher.launchPersistent(try config(release: "rel-1"))
        await waitFor("commit:player", in: fixture)
        fixture.surface.current = fixture.builder.lastRuntime
        fixture.surface.reusablePanels = fixture.builder.lastPanels
        fixture.surface.stageInstalled = true
        fixture.builder.lastPlayer?.emit(.clip(clip: "idle-loop", kind: .pose, rate: 1))
        fixture.clearEvents()

        fixture.launcher.launchPersistent(try config(release: "rel-2", duration: 3))
        await waitFor("commit:player", in: fixture)

        XCTAssertEqual(fixture.events, [
            // The current mascot plays on while the release downloads.
            "deliver:Walker",
            "prepare",
            "rebuild:player:Walker:reuses-stage",
            "commit:player",
            "didCommit:Walker"
        ])
    }

    func testAMascotWhoseFilesAreAllHereNeverShowsTheCard() async throws {
        let fixture = makeFixture(missingMedia: false)

        fixture.launcher.launchPersistent(try config(release: "rel-1"))
        await waitFor("commit:player", in: fixture)

        XCTAssertFalse(VideoPreparationActivityCenter.shared.activationRequiredDownload)
    }

    func testAMascotWithFilesToFetchShowsTheCardWhileTheyDownload() async throws {
        let fixture = makeFixture(missingMedia: true)

        fixture.launcher.launchPersistent(try config(release: "rel-1"))
        await waitFor("deliver:Walker", in: fixture)
        try? await Task.sleep(nanoseconds: 20_000_000)

        XCTAssertTrue(VideoPreparationActivityCenter.shared.activationRequiredDownload)
        XCTAssertEqual(VideoPreparationActivityCenter.shared.activationName, "Walker")
    }

    // MARK: - Fixture

    private final class Fixture {
        let launcher: MascotLauncher
        let surface: PlayerLaunchSurface
        let builder: PlayerBuilderSpy
        let log: EventLog

        init(launcher: MascotLauncher, surface: PlayerLaunchSurface, builder: PlayerBuilderSpy, log: EventLog) {
            self.launcher = launcher
            self.surface = surface
            self.builder = builder
            self.log = log
        }

        /// Runs while the delivery prepares, before the launch goes on.
        @MainActor var onDeliver: () -> Void = {}
        @MainActor var events: [String] { log.values }
        @MainActor func clearEvents() { log.values = [] }
    }

    private func makeFixture(missingMedia: Bool = true, isEnabled: Bool = true) -> Fixture {
        let log = EventLog()
        let cache = VideoCache(
            cacheDir: FileManager.default.temporaryDirectory.appendingPathComponent("launch-\(UUID().uuidString)"),
            downloader: OfflineDownloader(),
            validateVideo: { _ in true }
        )
        let builder = PlayerBuilderSpy(log: log, keep: { [weak self] in self?.panels.append(contentsOf: $0) })
        let surface = PlayerLaunchSurface(log: log, controlContext: makeControlContext())
        surface.isEnabled = isEnabled
        var fixture: Fixture?
        let launcher = MascotLauncher(
            surface: surface,
            panelBuilder: builder,
            startingShell: MascotStartingShell(),
            didCommitRuntime: { config in log.values.append("didCommit:\(config.name)") },
            resizeState: MascotOverlayResizeState(
                preferences: MascotOverlayPreferences(defaults: UserDefaults(suiteName: "player-launch-\(UUID().uuidString)")!)
            ),
            displayState: MascotOverlayDisplayState(),
            panelInstallCoordinator: MascotOverlayPanelInstallCoordinator(delegateWindow: { _ in }),
            panelInteractionCoordinator: MascotOverlayPanelInteractionCoordinator(
                openQuickActions: { _ in },
                installOriginProvider: { _ in },
                beginMovementDrag: {},
                notifyDragBegan: {},
                endMovementDrag: { _, _ in },
                notifyDragEnded: { _ in .place }
            ),
            hudLayout: MascotHUDLayout(host: HUDHost()),
            permissionPanelLifecycleCoordinator: MascotPermissionPanelLifecycleCoordinator(
                host: LifecycleHost(),
                inputCoordinator: MascotPermissionInputCoordinator(surface: InputSurface())
            ),
            resolveDelivery: { config in
                var document = MascotDeliveryDocument(data: Self.delivery(name: config.name, release: config.version, duration: config.edges.first?.duration ?? 2))!
                document.applyMacUpgrades()
                return MascotPlayableDelivery(
                    config: config,
                    document: document,
                    source: .owner(resourceId: "m-1"),
                    mascotKey: "owner:m-1"
                )
            },
            prepareDelivery: { playable, _, progress in
                log.values.append("deliver:\(playable.config.name)")
                fixture?.onDeliver()
                if missingMedia { progress(0.5) }
                return playable.prepared(cache: cache)
            },
            hasMissingMedia: { _ in missingMedia }
        )
        let made = Fixture(launcher: launcher, surface: surface, builder: builder, log: log)
        fixture = made
        return made
    }

    private func waitFor(_ event: String, in fixture: Fixture, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<50 {
            if fixture.events.contains(event) { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for \(event); events: \(fixture.events)", file: file, line: line)
    }

    /// The release id rides in `version`, so the resolver can tell releases
    /// apart.
    private func config(release: String, duration: Double = 2) throws -> MaskoAnimationConfig {
        struct Envelope: Decodable { let runtimeGraph: MascotRuntimeGraph }
        let graph = try JSONDecoder().decode(
            Envelope.self,
            from: Self.delivery(name: "Walker", release: release, duration: duration)
        ).runtimeGraph
        return MaskoAnimationConfig(
            version: release,
            name: graph.name,
            initialNode: graph.initialNode,
            autoPlay: graph.autoPlay,
            nodes: graph.nodes,
            edges: graph.edges,
            inputs: graph.inputs,
            physics: graph.physics
        )
    }

    private static func delivery(name: String, release: String, duration: Double) -> Data {
        Data("""
        {
          "deliverySchemaVersion": 1, "playerContract": 1, "requires": [], "target": "macos", "mode": "selected",
          "release": {"id": "\(release)"},
          "runtimeGraph": {
            "runtimeGraphSchemaVersion": 1, "version": "\(release)", "name": "\(name)", "initialNode": "idle", "autoPlay": true,
            "nodes": [{"id": "idle", "name": "Idle"}],
            "inputs": [],
            "edges": [{"id": "idle-loop", "source": "idle", "target": "idle", "isLoop": true, "duration": \(duration),
                       "videos": {"hevc": "https://cdn.test/idle-\(release).mov"}}]
          }
        }
        """.utf8)
    }

    private func makeControlContext() -> OverlayControlContext {
        let sandbox = TestSandbox()
        let store = NotificationStore(storageDirectory: sandbox.directory)
        sandboxes.append(sandbox)
        notifications.append(store)
        let sessionReader = SessionReader()
        let interactionSurface = ControlSurfaceTestFactory.interactionSurface(for: store)
        let terminalFocusChannel = TerminalFocusChannel(
            sessionReader: sessionReader,
            terminalFocusHandler: { _, _, _ in },
            sessionFocusHandler: { _ in },
            codexBridgeFocusHandler: { _ in false }
        )
        let focusSurface = ControlFocusSurface(
            interactionSurface: interactionSurface,
            sessionReader: sessionReader,
            interactionActionRouter: InteractionActionRouter(
                resolver: store.controlResponseResolver,
                interactionReader: store,
                sessionReader: sessionReader,
                terminalFocusChannel: terminalFocusChannel
            ),
            terminalFocusChannel: terminalFocusChannel,
            sessionListOpenHandler: {}
        )
        return OverlayControlContext(
            controlSessionSurface: ControlSessionSurface(sessionReader: sessionReader),
            controlInteractionSurface: interactionSurface,
            agentStatsChannel: ControlSurfaceTestFactory.agentStatsChannel(),
            controlFocusSurface: focusSurface,
            hotkeyManager: GlobalHotkeyManager(),
            sessionSwitcherStore: SessionSwitcherStore(),
            mascotInputBus: NoopMascotInputBus(),
            interactionObserver: nil
        )
    }
}

@MainActor
private final class EventLog {
    var values: [String] = []
}

@MainActor
private final class PlayerLaunchSurface: MascotLaunchSurface {
    private let log: EventLog
    let controlContext: OverlayControlContext
    var current: MascotPlayerRuntime?
    var reusablePanels: MascotOverlayPanelSet?
    var stageInstalled = false
    private let model = MascotPlayerOverlayModel()

    init(log: EventLog, controlContext: OverlayControlContext) {
        self.log = log
        self.controlContext = controlContext
    }

    var isEnabled = true
    var sizePixels: Int { 160 }
    func context(sidePixels: Int) -> MascotOverlayConstructionContext {
        MascotOverlayConstructionContext(
            saved: MascotOverlayConstructionSpec.SavedPreferences(sidePixels: sidePixels, savedOrigin: .zero, savedOpacity: 1, hasSavedOrigin: false),
            screenFrame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )
    }
    func reusablePanelSet() -> MascotOverlayPanelSet? { reusablePanels }
    func prepareReplacement() {
        log.values.append("prepare")
        current?.tearDown()
    }
    func reassert() {}
    func commit(_ runtime: MascotLaunchCommit) {
        log.values.append(runtime.runtime == nil ? "commit:none" : "commit:player")
    }
    func applyPosition(_ position: CGPoint) {}
    var currentPlayerRuntime: MascotPlayerRuntime? { current }
    var currentMascotName: String? { current?.prepared.config.name }
    func playerOverlayModel() -> (model: MascotPlayerOverlayModel, isInstalled: Bool) {
        (model, stageInstalled)
    }
    func preparePersistentConfig(_ config: MaskoAnimationConfig) -> MaskoAnimationConfig { config }
}

@MainActor
private final class PlayerBuilderSpy: MascotPanelBuilding {
    private let log: EventLog
    private let keep: ([OverlayPanel]) -> Void
    private(set) var lastPlayer: FakeMascotPlayer?
    private(set) var lastRuntime: MascotPlayerRuntime?
    private(set) var lastPanels: MascotOverlayPanelSet?

    init(log: EventLog, keep: @escaping ([OverlayPanel]) -> Void) {
        self.log = log
        self.keep = keep
    }

    func build(
        request: MascotRuntimeRequest,
        context: MascotOverlayConstructionContext,
        currentMascotSize: @escaping () -> CGFloat,
        onPositionChanged: @escaping (CGPoint) -> Void,
        activationId: UUID,
        inputs: MascotPanelBuildInputs
    ) -> MascotPanelBuilder.Launch {
        let mascot = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 160))
        let permission = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10))
        keep([mascot, permission])
        let panels = MascotOverlayPanelSet(mascotPanel: mascot, permissionPanel: permission)
        lastPanels = panels
        return launch(request, panels: panels, verb: "build", displayState: inputs.displayState)
    }

    func rebuild(
        in panelSet: MascotOverlayPanelSet,
        request: MascotRuntimeRequest,
        context: MascotOverlayConstructionContext,
        currentMascotSize: @escaping () -> CGFloat,
        onPositionChanged: @escaping (CGPoint) -> Void,
        activationId: UUID,
        inputs: MascotPanelBuildInputs
    ) -> MascotPanelBuilder.Launch {
        launch(request, panels: panelSet, verb: "rebuild", displayState: inputs.displayState)
    }

    private func launch(
        _ request: MascotRuntimeRequest,
        panels: MascotOverlayPanelSet,
        verb: String,
        displayState: MascotOverlayDisplayState
    ) -> MascotPanelBuilder.Launch {
        let prepared = request.prepared
        log.values.append("\(verb):player:\(prepared.config.name)\(request.reusesContent ? ":reuses-stage" : "")")
        let player = FakeMascotPlayer()
        let runtime = MascotPlayerRuntime(prepared: prepared, presenter: nil, bus: nil, makePlayer: { _, _ in player })
        lastPlayer = player
        lastRuntime = runtime
        return MascotPanelBuilder.Launch(
            panelSet: panels,
            observerPanel: panels.mascotPanel!,
            runtime: runtime,
            physicsEngine: PhysicsEngine()
        )
    }
}

private struct OfflineDownloader: VideoDownloading {
    func download(
        from url: URL,
        to stagingURL: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> VideoDownloadResponse {
        throw URLError(.notConnectedToInternet)
    }
}

@MainActor
private final class SessionReader: ControlSessionReading {
    var sessions: [AgentSession] = []
    var activeSessions: [AgentSession] { [] }
    var runningSessions: [AgentSession] { [] }
    var totalActiveSubagents: Int { 0 }
    var totalCompactCount: Int { 0 }
}

@MainActor
private final class HUDHost: MascotHUDLayoutHost {
    var mascotFrameForHUD: NSRect?
    var statsFrameForPermissionHUD: NSRect?
    var hasMascotPermissionPanelForHUD = false
    var isExpandedPresentationActiveForPermissionHUD = false
    var permissionScreenFrameForHUD: NSRect = .zero
    func setMascotFrameForHUD(_ frame: NSRect, animated: Bool) {}
    func setPermissionPanelFrameForHUD(_ frame: NSRect) {}
    func syncMascotRuntimeAfterResize(side: CGFloat, origin: CGPoint) {}
    func syncMascotDebugInsetsAfterResize() {}
}

@MainActor
private final class LifecycleHost: MascotPermissionPanelLifecycleHost {
    var permissionPanelForLifecycle: NSPanel?
    var activeRequestIDsForLifecycle: Set<UUID> = []
    func focusPermissionPanelForLifecycle(_ panel: NSPanel) {}
    func schedulePermissionPanelLifecycleReposition() {}
    func dismissResolvedExpandedRequestForLifecycle(activeRequestIds: Set<UUID>) {}
}

@MainActor
private final class InputSurface: MascotPermissionInputSurface {
    func onActiveRequestsChanged(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token { UUID() }
    func onRequestTextInputFocus(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token { UUID() }
    func removeLifecycleHandler(_ token: ControlInteractionLifecycleEvents.Token) {}
}
