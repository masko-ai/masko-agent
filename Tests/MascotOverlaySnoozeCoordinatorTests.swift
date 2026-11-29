import XCTest
@testable import masko

@MainActor
final class MascotOverlaySnoozeCoordinatorTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var preferences: MascotOverlayPreferences!
    private var runtime: MascotOverlaySnoozeRuntimeSpy!
    private var scheduler: SnoozeSchedulerSpy!
    private var coordinator: MascotOverlaySnoozeCoordinator!
    private let now = Date(timeIntervalSince1970: 1_000)

    override func setUp() {
        super.setUp()
        suiteName = "MascotOverlaySnoozeCoordinatorTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        preferences = MascotOverlayPreferences(defaults: defaults)
        runtime = MascotOverlaySnoozeRuntimeSpy()
        scheduler = SnoozeSchedulerSpy()
        coordinator = MascotOverlaySnoozeCoordinator(
            isActive: { self.runtime.isOverlayActive },
            isEnabled: { self.runtime.isOverlayEnabled },
            currentConfig: { self.runtime.currentConfig },
            showToast: { self.runtime.events.append("toast:\($0)") },
            hideOverlay: { self.runtime.events.append("hide:\($0)") },
            showConfigOverlay: { self.runtime.events.append("showConfig:\($0.name)") },
            preferences: preferences,
            now: { self.now },
            scheduleWake: scheduler.schedule(interval:wake:)
        )
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        coordinator = nil
        scheduler = nil
        runtime = nil
        preferences = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testTimedSnoozePersistsHidesAndSchedulesWake() {
        runtime.isOverlayActive = true
        runtime.currentConfig = makeConfig(name: "Sleeping Mascot")

        coordinator.snooze(minutes: 15)

        XCTAssertTrue(coordinator.isSnoozed)
        XCTAssertEqual(coordinator.snoozeEndDate, now.addingTimeInterval(900))
        XCTAssertEqual(preferences.snoozeEndDate, now.addingTimeInterval(900))
        XCTAssertEqual(scheduler.intervals, [900])
        XCTAssertEqual(runtime.events, [
            "toast:15",
            "hide:false",
        ])
    }

    func testIndefiniteSnoozeDoesNotScheduleWake() {
        runtime.isOverlayActive = true
        runtime.currentConfig = makeConfig(name: "Sleeping Mascot")

        coordinator.snooze(minutes: 0)

        XCTAssertTrue(coordinator.isSnoozed)
        XCTAssertEqual(coordinator.snoozeEndDate, .distantFuture)
        XCTAssertEqual(preferences.snoozeEndDate, .distantFuture)
        XCTAssertEqual(scheduler.intervals, [])
        XCTAssertEqual(runtime.events, [
            "toast:0",
            "hide:false",
        ])
    }

    func testWakeClearsStateBeforeRestoringConfig() {
        runtime.isOverlayActive = true
        runtime.currentConfig = makeConfig(name: "Wake Mascot")
        coordinator.snooze(minutes: 1)
        runtime.events = []

        coordinator.wakeFromSnooze()

        XCTAssertFalse(coordinator.isSnoozed)
        XCTAssertNil(coordinator.snoozeEndDate)
        XCTAssertNil(preferences.snoozeEndDate)
        XCTAssertEqual(scheduler.timers.first?.invalidateCount, 1)
        XCTAssertEqual(runtime.events, ["showConfig:Wake Mascot"])
    }

    func testWakeWhileDisabledClearsStateWithoutRestoringConfig() {
        runtime.isOverlayActive = true
        runtime.currentConfig = makeConfig(name: "Disabled Mascot")
        coordinator.snooze(minutes: 1)
        runtime.isOverlayEnabled = false
        runtime.events = []

        coordinator.wakeFromSnooze()

        XCTAssertFalse(coordinator.isSnoozed)
        XCTAssertNil(coordinator.snoozeEndDate)
        XCTAssertNil(preferences.snoozeEndDate)
        XCTAssertEqual(scheduler.timers.first?.invalidateCount, 1)
        XCTAssertEqual(runtime.events, [])
    }

    func testCancelClearsStateWithoutRestoringConfig() {
        runtime.isOverlayActive = true
        runtime.currentConfig = makeConfig(name: "Cancel Mascot")
        coordinator.snooze(minutes: 1)
        runtime.events = []

        coordinator.cancelSnooze()

        XCTAssertFalse(coordinator.isSnoozed)
        XCTAssertNil(coordinator.snoozeEndDate)
        XCTAssertNil(preferences.snoozeEndDate)
        XCTAssertEqual(scheduler.timers.first?.invalidateCount, 1)
        XCTAssertEqual(runtime.events, [])
    }

    func testSnoozeNoopsWhenInactiveOrMissingConfig() {
        coordinator.snooze(minutes: 1)
        XCTAssertEqual(runtime.events, [])
        XCTAssertEqual(scheduler.intervals, [])
        XCTAssertFalse(coordinator.isSnoozed)

        runtime.isOverlayActive = true
        coordinator.snooze(minutes: 1)
        XCTAssertEqual(runtime.events, [])
        XCTAssertEqual(scheduler.intervals, [])
        XCTAssertFalse(coordinator.isSnoozed)
    }

    func testRestoreFutureSnoozeSetsHiddenStateAndSchedulesRemainingWake() {
        preferences.snoozeEndDate = now.addingTimeInterval(60)
        let config = makeConfig(name: "Restored Mascot")

        let handled = coordinator.restoreIfNeeded(config: config)

        XCTAssertTrue(handled)
        XCTAssertTrue(coordinator.isSnoozed)
        XCTAssertEqual(coordinator.snoozeEndDate, now.addingTimeInterval(60))
        XCTAssertEqual(scheduler.intervals, [60])
        XCTAssertEqual(runtime.events, [])
    }

    func testRestoreExpiredSnoozeClearsTimestampAndFallsThrough() {
        preferences.snoozeEndDate = now.addingTimeInterval(-10)

        let handled = coordinator.restoreIfNeeded(config: makeConfig(name: "Expired Mascot"))

        XCTAssertFalse(handled)
        XCTAssertFalse(coordinator.isSnoozed)
        XCTAssertNil(preferences.snoozeEndDate)
        XCTAssertEqual(scheduler.intervals, [])
    }

    func testRestoreFutureSnoozeWithoutConfigClearsTimestampAndFallsThrough() {
        preferences.snoozeEndDate = now.addingTimeInterval(60)

        let handled = coordinator.restoreIfNeeded(config: nil)

        XCTAssertFalse(handled)
        XCTAssertFalse(coordinator.isSnoozed)
        XCTAssertNil(preferences.snoozeEndDate)
        XCTAssertEqual(scheduler.intervals, [])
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

private final class MascotOverlaySnoozeRuntimeSpy {
    var events: [String] = []
    var isOverlayActive = false
    var isOverlayEnabled = true
    var currentConfig: MaskoAnimationConfig?
}

@MainActor
private final class SnoozeSchedulerSpy {
    private(set) var intervals: [TimeInterval] = []
    private(set) var timers: [SnoozeTimerSpy] = []
    private(set) var wakes: [@MainActor () -> Void] = []

    func schedule(interval: TimeInterval, wake: @escaping @MainActor () -> Void) -> (any MascotOverlaySnoozeTimer)? {
        let timer = SnoozeTimerSpy()
        intervals.append(interval)
        timers.append(timer)
        wakes.append(wake)
        return timer
    }
}

private final class SnoozeTimerSpy: MascotOverlaySnoozeTimer {
    private(set) var invalidateCount = 0

    func invalidate() {
        invalidateCount += 1
    }
}
