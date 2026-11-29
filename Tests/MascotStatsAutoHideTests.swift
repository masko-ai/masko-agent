import XCTest
@testable import masko

@MainActor
final class MascotStatsAutoHideTests: XCTestCase {
    private var suiteName: String!
    private var displayState: MascotOverlayDisplayState!
    private var timers: AutoHideTimerFactorySpy!
    private var runner: AutoHideAnimationRunnerSpy!
    private var isOverlayActive = true

    override func setUp() {
        super.setUp()
        suiteName = "MascotStatsAutoHideTests-\(UUID().uuidString)"
        displayState = MascotOverlayDisplayState(
            preferences: MascotOverlayPreferences(defaults: UserDefaults(suiteName: suiteName)!)
        )
        timers = AutoHideTimerFactorySpy()
        runner = AutoHideAnimationRunnerSpy()
        isOverlayActive = true
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        displayState = nil
        timers = nil
        runner = nil
        super.tearDown()
    }

    func testIdleRefreshSchedulesHideThatFadesThenOrdersOutTheStatsPill() {
        let autoHide = makeAutoHide()

        autoHide.refresh(isWorking: false, delay: 12)

        XCTAssertEqual(timers.delays, [12])
        XCTAssertFalse(autoHide.isAutoHidden)

        timers.timers[0].fire()

        XCTAssertTrue(autoHide.isAutoHidden)
        XCTAssertEqual(runner.durations, [0.6])
        XCTAssertEqual(displayState.statsAutoHideOpacity, 0)
        XCTAssertFalse(displayState.isStatsAutoHidden)

        runner.completions[0]?()

        XCTAssertTrue(displayState.isStatsAutoHidden)
    }

    func testWorkingRefreshCancelsPendingHide() {
        let autoHide = makeAutoHide()

        autoHide.refresh(isWorking: false, delay: 12)
        autoHide.refresh(isWorking: true, delay: 12)

        XCTAssertEqual(timers.timers[0].invalidateCount, 1)
        XCTAssertFalse(autoHide.isAutoHidden)
        XCTAssertEqual(runner.durations, [])
    }

    func testWorkingRefreshFadesAHiddenPillBackIn() {
        let autoHide = makeAutoHide()
        autoHide.refresh(isWorking: false, delay: 12)
        timers.timers[0].fire()
        runner.completions[0]?()

        autoHide.refresh(isWorking: true, delay: 12)

        XCTAssertFalse(autoHide.isAutoHidden)
        XCTAssertEqual(runner.durations, [0.6, 0.4])
        XCTAssertFalse(displayState.isStatsAutoHidden)
        XCTAssertEqual(displayState.statsAutoHideOpacity, 1)
    }

    func testAHiddenPillCanComeBackAfterTheMascotLeft() {
        let autoHide = makeAutoHide()
        autoHide.refresh(isWorking: false, delay: 12)
        timers.timers[0].fire()
        isOverlayActive = false

        autoHide.refresh(isWorking: true, delay: 12)

        XCTAssertFalse(autoHide.isAutoHidden)
    }

    func testHideCompletionNoOpsAfterReset() {
        let autoHide = makeAutoHide()
        autoHide.refresh(isWorking: false, delay: 12)
        timers.timers[0].fire()

        autoHide.reset()
        runner.completions[0]?()

        XCTAssertFalse(autoHide.isAutoHidden)
        XCTAssertFalse(displayState.isStatsAutoHidden)
        XCTAssertEqual(displayState.statsAutoHideOpacity, 1)
    }

    func testResetCancelsActiveTimer() {
        let autoHide = makeAutoHide()

        autoHide.refresh(isWorking: false, delay: 12)
        autoHide.reset()
        autoHide.reset()

        XCTAssertEqual(timers.timers[0].invalidateCount, 1)
    }

    func testInactiveOverlayDoesNothing() {
        isOverlayActive = false
        let autoHide = makeAutoHide()

        autoHide.refresh(isWorking: false, delay: 12)

        XCTAssertEqual(timers.timers.count, 0)
    }

    func testTimerFiringAfterTheMascotLeftDoesNotHide() {
        let autoHide = makeAutoHide()
        autoHide.refresh(isWorking: false, delay: 12)
        isOverlayActive = false

        timers.timers[0].fire()

        XCTAssertFalse(autoHide.isAutoHidden)
        XCTAssertEqual(runner.durations, [])
    }

    private func makeAutoHide() -> MascotStatsAutoHide {
        MascotStatsAutoHide(
            displayState: displayState,
            isOverlayActive: { [unowned self] in self.isOverlayActive },
            timerFactory: timers.makeTimer,
            animationRunner: runner.run
        )
    }
}

@MainActor
private final class AutoHideTimerFactorySpy {
    var delays: [TimeInterval] = []
    var timers: [AutoHideTimerSpy] = []

    func makeTimer(delay: TimeInterval, action: @escaping @MainActor () -> Void) -> any MascotAutoHideTimer {
        delays.append(delay)
        let timer = AutoHideTimerSpy(action: action)
        timers.append(timer)
        return timer
    }
}

@MainActor
private final class AutoHideTimerSpy: MascotAutoHideTimer {
    private let action: @MainActor () -> Void
    var invalidateCount = 0

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    func invalidate() {
        invalidateCount += 1
    }

    func fire() {
        action()
    }
}

@MainActor
private final class AutoHideAnimationRunnerSpy {
    var durations: [TimeInterval] = []
    var completions: [(@MainActor () -> Void)?] = []

    func run(
        duration: TimeInterval,
        animations: @escaping @MainActor () -> Void,
        completion: (@MainActor () -> Void)?
    ) {
        durations.append(duration)
        completions.append(completion)
        animations()
    }
}
