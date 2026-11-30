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

        let prepared = manager.preparePersistentConfig(MascotFixtures.idleOnly(name: "New Mascot"))

        XCTAssertEqual(prepared.name, "New Mascot")
        XCTAssertEqual(manager.currentConfig?.name, "New Mascot")
        let data = try XCTUnwrap(MascotOverlayPreferences().overlayConfigData)
        let saved = try JSONDecoder().decode(MaskoAnimationConfig.self, from: data)
        XCTAssertEqual(saved.name, "New Mascot")
    }

    func testAccountChangeTeardownForgetsTheSavedMascot() {
        let manager = OverlayManager()
        _ = manager.preparePersistentConfig(MascotFixtures.idleOnly(name: "Leaving"))

        manager.resetMascotStateForAccountChange()

        XCTAssertNil(manager.currentConfig)
        XCTAssertNil(manager.currentRuntime)
        XCTAssertFalse(manager.isOverlayActive)
        XCTAssertNil(MascotOverlayPreferences().overlayConfigData)
    }
}
