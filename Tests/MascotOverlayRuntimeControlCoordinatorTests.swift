import XCTest
@testable import masko

@MainActor
final class MascotOverlayRuntimeControlCoordinatorTests: XCTestCase {
    func testRefreshUpdatesAutoHideOnly() {
        let fixture = makePlayer()
        let autoHideUpdates = AutoHideUpdateRecorder()
        let coordinator = makeCoordinator(
            runtime: fixture.runtime,
            config: makeConfig(),
            isAnySessionWorking: true,
            autoHideUpdates: autoHideUpdates
        )
        let callsBefore = fixture.player.calls

        coordinator.refreshMascotInputSnapshot()

        XCTAssertEqual(autoHideUpdates.values, [true])
        XCTAssertEqual(fixture.player.calls, callsBefore, "a refresh tells the player nothing")
    }

    func testHandleEventTriggerRefreshesAutoHideAndFiresEventTrigger() {
        let fixture = makePlayer()
        let autoHideUpdates = AutoHideUpdateRecorder()
        let coordinator = makeCoordinator(
            runtime: fixture.runtime,
            config: makeConfig(),
            isAnySessionWorking: false,
            autoHideUpdates: autoHideUpdates
        )

        coordinator.handleEventTrigger(MascotRuntimeEventTrigger(name: "PermissionRequest"))

        XCTAssertEqual(autoHideUpdates.values, [false])
        XCTAssertEqual(fixture.player.calls.last, "fire agent::PermissionRequest")
        XCTAssertFalse(fixture.player.calls.contains("set behavior::working true"))
    }

    func testSetMascotInputDelegatesToThePlayer() {
        let fixture = makePlayer()
        let autoHideUpdates = AutoHideUpdateRecorder()
        let coordinator = makeCoordinator(
            runtime: fixture.runtime,
            config: makeConfig(),
            autoHideUpdates: autoHideUpdates
        )

        coordinator.setMascotInput(name: "behavior::working", value: .bool(true))

        XCTAssertEqual(fixture.player.calls.last, "set behavior::working true")
    }

    func testSupportsMascotInputChecksFlatAndGroupedInputsNotDeclarationsAlone() {
        let config = makeConfig()
        let autoHideUpdates = AutoHideUpdateRecorder()
        let coordinator = makeCoordinator(
            runtime: nil,
            config: config,
            autoHideUpdates: autoHideUpdates
        )

        // Declared but read by no move: nothing would play, so apps fall back.
        XCTAssertFalse(coordinator.supportsMascotInput("behavior::working"))
        XCTAssertTrue(coordinator.supportsMascotInput("agent::PermissionRequest"))
        XCTAssertTrue(coordinator.supportsMascotInput("behavior::attention"))
        XCTAssertFalse(coordinator.supportsMascotInput("unknown::input"))
    }

    func testSupportsMascotInputReturnsFalseWithoutConfig() {
        let autoHideUpdates = AutoHideUpdateRecorder()
        let coordinator = makeCoordinator(
            runtime: nil,
            config: nil,
            autoHideUpdates: autoHideUpdates
        )

        XCTAssertFalse(coordinator.supportsMascotInput("behavior::working"))
    }

    private struct PlayerFixture {
        let runtime: MascotPlayerRuntime
        let player: FakeMascotPlayer
    }

    /// A started player for the test canvas.
    private func makePlayer() -> PlayerFixture {
        let config = makeConfig()
        var document = MascotDeliveryDocument.wrapping(config)
        document.applyMacUpgrades()
        let cache = VideoCache(
            cacheDir: FileManager.default.temporaryDirectory.appendingPathComponent("runtime-control-\(UUID().uuidString)"),
            downloader: RuntimeControlNoDownloads(),
            validateVideo: { _ in true }
        )
        let prepared = MascotPlayableDelivery(
            config: config,
            document: document,
            source: nil,
            mascotKey: "config:\(config.name)"
        ).prepared(cache: cache)
        let player = FakeMascotPlayer()
        let runtime = MascotPlayerRuntime(
            prepared: prepared,
            presenter: nil,
            bus: nil,
            cache: cache,
            makePlayer: { _, _ in player }
        )
        player.emit(.clip(clip: "idle-loop", kind: .pose, rate: 1))
        return PlayerFixture(runtime: runtime, player: player)
    }

    private func makeCoordinator(
        runtime: MascotPlayerRuntime?,
        config: MaskoAnimationConfig?,
        isAnySessionWorking: Bool = false,
        autoHideUpdates: AutoHideUpdateRecorder
    ) -> MascotOverlayRuntimeControlCoordinator {
        MascotOverlayRuntimeControlCoordinator(
            runtime: { runtime },
            config: { config },
            isAnySessionWorking: { isAnySessionWorking },
            updateAutoHide: { autoHideUpdates.values.append($0) }
        )
    }

    private func makeConfig() -> MaskoAnimationConfig {
        MaskoAnimationConfig(
            version: "1.0",
            name: "Runtime Control Mascot",
            initialNode: "idle",
            autoPlay: true,
            nodes: [
                MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil),
                MaskoAnimationNode(id: "alert", name: "Alert", transparentThumbnailUrl: nil),
                MaskoAnimationNode(id: "focus", name: "Focus", transparentThumbnailUrl: nil),
            ],
            edges: [
                MaskoAnimationEdge(
                    id: "idle-loop",
                    source: "idle",
                    target: "idle",
                    isLoop: true,
                    duration: 1.0,
                    conditions: nil,
                    conditionGroups: nil,
                    videos: MaskoAnimationVideos(webm: nil, hevc: nil),
                    priority: nil,
                    speed: nil,
                    sound: nil,
                    movement: nil
                ),
                MaskoAnimationEdge(
                    id: "idle-alert",
                    source: "idle",
                    target: "alert",
                    isLoop: false,
                    duration: 1.0,
                    conditions: [
                        MaskoAnimationCondition(input: "agent::PermissionRequest", value: .bool(true)),
                    ],
                    conditionGroups: nil,
                    videos: MaskoAnimationVideos(webm: nil, hevc: nil),
                    priority: nil,
                    speed: nil,
                    sound: nil,
                    movement: nil
                ),
                MaskoAnimationEdge(
                    id: "idle-focus",
                    source: "idle",
                    target: "focus",
                    isLoop: false,
                    duration: 1.0,
                    conditions: nil,
                    conditionGroups: [[
                        MaskoAnimationCondition(input: "behavior::attention", value: .bool(true)),
                    ]],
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
                MaskoAnimationInput(
                    name: "behavior::attention",
                    type: "boolean",
                    defaultValue: .bool(false),
                    system: nil
                ),
            ],
            physics: nil
        )
    }
}

@MainActor
private final class AutoHideUpdateRecorder {
    var values: [Bool] = []
}

private struct RuntimeControlNoDownloads: VideoDownloading {
    func download(
        from url: URL,
        to stagingURL: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> VideoDownloadResponse {
        throw URLError(.notConnectedToInternet)
    }
}
