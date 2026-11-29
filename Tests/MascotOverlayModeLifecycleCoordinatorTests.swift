import XCTest
@testable import masko

@MainActor
final class MascotOverlayModeLifecycleCoordinatorTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var preferences: MascotOverlayPreferences!
    private var host: MascotModeLifecycleHostSpy!
    private var coordinator: MascotOverlayModeLifecycleCoordinator!
    private let now = Date(timeIntervalSince1970: 1_000)

    override func setUp() {
        super.setUp()
        suiteName = "MascotOverlayModeLifecycleCoordinatorTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        preferences = MascotOverlayPreferences(defaults: defaults)
        host = MascotModeLifecycleHostSpy()
        coordinator = MascotOverlayModeLifecycleCoordinator(
            host: host,
            preferences: preferences,
            now: { self.now }
        )
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        coordinator = nil
        host = nil
        preferences = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testDisablePersistsModeAndHidesAllOverlayPanels() {
        coordinator.disableOverlay()

        XCTAssertFalse(defaults.bool(forKey: "overlay_enabled"))
        XCTAssertEqual(host.events, [
            "setEnabled:false",
            "cancelSnooze",
            "persistMascotOrigin",
            "teardown:false",
        ])
    }

    func testRestoreDisabledModeKeepsAllOverlayPanelsHidden() {
        defaults.set(false, forKey: "overlay_enabled")

        coordinator.restoreIfNeeded()

        XCTAssertEqual(host.events, [])
    }

    func testRestoreConfigRefreshesAutoHide() throws {
        defaults.set(true, forKey: "overlay_enabled")
        defaults.set(try encodedConfig(name: "Config Mascot"), forKey: "overlay_config")
        host.isAnySessionWorking = true

        coordinator.restoreIfNeeded()

        XCTAssertEqual(host.events, [
            "restoreSnoozed:Config Mascot",
            "showConfig:Config Mascot",
            "autoHide:true",
        ])
    }

    func testRestoreWithoutConfigIgnoresALeftoverVideoURL() {
        // Older versions saved a looping video URL here; it no longer restores.
        defaults.set(true, forKey: "overlay_enabled")
        defaults.set("https://example.com/loop.webm", forKey: "overlay_url")

        coordinator.restoreIfNeeded()

        XCTAssertEqual(host.events, ["restoreSnoozed:nil"])
    }

    func testFutureSnoozeRestoresHiddenStateAndSchedulesWake() throws {
        defaults.set(true, forKey: "overlay_enabled")
        defaults.set(try encodedConfig(name: "Sleeping Mascot"), forKey: "overlay_config")
        preferences.snoozeEndDate = now.addingTimeInterval(60)
        host.restoreSnoozedResult = true

        coordinator.restoreIfNeeded()

        XCTAssertEqual(host.events, [
            "restoreSnoozed:Sleeping Mascot",
        ])
    }

    func testUnrestoredSnoozeFallsThroughToConfigRestore() throws {
        defaults.set(true, forKey: "overlay_enabled")
        defaults.set(try encodedConfig(name: "Awake Mascot"), forKey: "overlay_config")
        preferences.snoozeEndDate = now.addingTimeInterval(-10)

        coordinator.restoreIfNeeded()

        XCTAssertEqual(host.events, [
            "restoreSnoozed:Awake Mascot",
            "showConfig:Awake Mascot",
            "autoHide:false",
        ])
    }

    func testEnableSavesModeAndSetsEnabled() {
        coordinator.enableOverlay()

        XCTAssertEqual(defaults.bool(forKey: "overlay_enabled"), true)
        XCTAssertEqual(host.events, ["setEnabled:true"])
    }

    private func encodedConfig(name: String) throws -> Data {
        try JSONEncoder().encode(makeConfig(name: name))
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

@MainActor
private final class MascotModeLifecycleHostSpy: MascotOverlayModeLifecycleHost {
    var events: [String] = []
    var isAnySessionWorking = false
    var restoreSnoozedResult = false

    var isAnySessionWorkingForModeRestore: Bool {
        isAnySessionWorking
    }

    func setMascotOverlayEnabledForModeLifecycle(_ enabled: Bool) {
        events.append("setEnabled:\(enabled)")
    }

    func cancelSnoozeForModeLifecycle() {
        events.append("cancelSnooze")
    }

    func persistCurrentMascotOriginForModeSwitch() {
        events.append("persistMascotOrigin")
    }

    func teardownMascotForModeSwitch(clearConfig: Bool) {
        events.append("teardown:\(clearConfig)")
    }

    func showConfigOverlayForModeLifecycle(_ config: MaskoAnimationConfig) {
        events.append("showConfig:\(config.name)")
    }

    func updateAutoHideAfterModeRestore(isWorking: Bool) {
        events.append("autoHide:\(isWorking)")
    }

    func restoreSnoozedOverlayForModeLifecycle(config: MaskoAnimationConfig?) -> Bool {
        events.append("restoreSnoozed:\(config?.name ?? "nil")")
        return restoreSnoozedResult
    }
}
