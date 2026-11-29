import XCTest
@testable import masko

/// OverlayManager-level checks for the config a launch saves and for the
/// teardown that takes the mascot off the desk.
@MainActor
final class OverlayManagerTeardownTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MascotOverlayPreferences().clearOverlayRestoreState()
    }

    override func tearDown() {
        MascotOverlayPreferences().clearOverlayRestoreState()
        super.tearDown()
    }

    func testPreparePersistentConfigSetsCurrentConfigAndSavesIt() throws {
        let manager = OverlayManager()

        let prepared = manager.preparePersistentConfig(makeConfig(name: "New Mascot"))

        XCTAssertEqual(prepared.name, "New Mascot")
        XCTAssertEqual(manager.currentConfig?.name, "New Mascot")
        let data = try XCTUnwrap(MascotOverlayPreferences().overlayConfigData)
        let saved = try JSONDecoder().decode(MaskoAnimationConfig.self, from: data)
        XCTAssertEqual(saved.name, "New Mascot")
    }

    func testAccountChangeTeardownForgetsTheSavedMascot() {
        let manager = OverlayManager()
        _ = manager.preparePersistentConfig(makeConfig(name: "Leaving"))

        manager.resetMascotStateForAccountChange()

        XCTAssertNil(manager.currentConfig)
        XCTAssertNil(manager.currentRuntime)
        XCTAssertFalse(manager.isOverlayActive)
        XCTAssertNil(MascotOverlayPreferences().overlayConfigData)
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
                    duration: 1.0,
                    conditions: nil,
                    conditionGroups: nil,
                    videos: MaskoAnimationVideos(webm: nil, hevc: nil),
                    priority: nil,
                    speed: nil,
                    sound: nil,
                    movement: nil
                ),
            ],
            inputs: nil,
            physics: nil
        )
    }
}
