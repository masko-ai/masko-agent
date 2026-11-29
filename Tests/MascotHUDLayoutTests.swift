import AppKit
import XCTest
@testable import masko

@MainActor
final class MascotHUDLayoutTests: XCTestCase {
    // MARK: - Mascot resize

    func testResizeMascotUpdatesPanelRuntimeDebugInsetsAndSchedulesHUD() {
        let host = HUDLayoutHostSpy()
        let scheduler = HUDSchedulerSpy()
        let layout = makeLayout(host: host, scheduler: scheduler)
        layout.config.contentSize = CGSize(width: 280, height: 80)

        layout.resizeMascot(to: 240, animated: true)

        XCTAssertEqual(host.setMascotFrames, [
            HUDLayoutHostSpy.SetFrame(
                frame: NSRect(x: 100, y: 60, width: 240, height: 240),
                animated: true
            )
        ])
        XCTAssertEqual(host.runtimeSyncs, [HUDLayoutHostSpy.RuntimeSync(side: 240, origin: CGPoint(x: 100, y: 60))])
        XCTAssertEqual(host.debugInsetSyncCount, 1)
        XCTAssertEqual(scheduler.pendingCount, 1)
        XCTAssertEqual(host.setPermissionFrames, [])

        scheduler.runNext()

        XCTAssertEqual(host.setPermissionFrames.count, 1)
    }

    func testLiveResizeRunsInsideInjectedTransaction() {
        let host = HUDLayoutHostSpy()
        let scheduler = HUDSchedulerSpy()
        let transaction = HUDLiveResizeTransactionSpy()
        let layout = MascotHUDLayout(
            host: host,
            preferences: testPreferences(),
            asyncScheduler: scheduler.schedule,
            liveResizeTransaction: transaction.run
        )

        layout.resizeMascotLive(to: 180)

        XCTAssertEqual(transaction.runCount, 1)
        XCTAssertEqual(host.setMascotFrames.first?.animated, false)
        XCTAssertEqual(host.setMascotFrames.first?.frame.size, CGSize(width: 180, height: 180))
    }

    func testResizePreservesAnimatedFlagFalse() {
        let host = HUDLayoutHostSpy()
        let layout = makeLayout(host: host, scheduler: HUDSchedulerSpy())

        layout.resizeMascot(to: 180, animated: false)

        XCTAssertEqual(host.setMascotFrames.first?.animated, false)
    }

    func testScheduleRepositionCoalescesUntilScheduledWorkRuns() {
        let host = HUDLayoutHostSpy()
        let scheduler = HUDSchedulerSpy()
        let layout = makeLayout(host: host, scheduler: scheduler)
        layout.config.contentSize = CGSize(width: 280, height: 80)

        layout.scheduleReposition()
        layout.scheduleReposition()

        XCTAssertEqual(scheduler.pendingCount, 1)

        scheduler.runNext()
        layout.scheduleReposition()

        XCTAssertEqual(scheduler.pendingCount, 1)
        XCTAssertEqual(host.setPermissionFrames.count, 1)
    }

    // MARK: - Permission panel

    func testResetConfigSchedulesRepositionOnContentSizeChange() {
        let scheduler = HUDSchedulerSpy()
        let layout = makeLayout(host: HUDLayoutHostSpy(), scheduler: scheduler)

        let config = layout.resetConfig()
        config.contentSize = CGSize(width: 320, height: 240)

        XCTAssertEqual(scheduler.pendingCount, 1)
    }

    func testSubOneScaleCannotFeedItsNarrowerWidthBackIntoLayout() {
        let preferences = testPreferences()
        preferences.dialogScale = 0.9
        let layout = MascotHUDLayout(host: HUDLayoutHostSpy(), preferences: preferences)
        let config = layout.resetConfig()

        // Simulate repeated measurements receiving the already-scaled outer
        // width. Only natural height is accepted; canonical layout width stays
        // 280 instead of recursively becoming 252, 227, and so on.
        for _ in 0..<5 {
            config.recordUnscaledContentSize(
                CGSize(width: config.contentSize.width, height: 64)
            )
        }

        XCTAssertEqual(
            config.unscaledSize.width,
            PermissionHUDConfig.unscaledLayoutWidth
        )
        XCTAssertEqual(config.contentSize.width, 252, accuracy: 0.001)
        XCTAssertEqual(config.contentSize.height, 57.6, accuracy: 0.001)
    }

    func testAboveOneScaleUsesTheSameCanonicalLayoutWidth() {
        let preferences = testPreferences()
        preferences.dialogScale = 1.4
        let layout = MascotHUDLayout(host: HUDLayoutHostSpy(), preferences: preferences)
        let config = layout.resetConfig()

        config.recordUnscaledContentSize(CGSize(width: 392, height: 70))

        XCTAssertEqual(config.unscaledSize.width, 280, accuracy: 0.001)
        XCTAssertEqual(config.contentSize, CGSize(width: 392, height: 98))
    }

    func testResetConfigKeepsInjectedDialogScalePreference() {
        let preferences = testPreferences()
        preferences.dialogScale = 1.4
        let layout = MascotHUDLayout(host: HUDLayoutHostSpy(), preferences: preferences)

        let config = layout.resetConfig()

        XCTAssertEqual(config.scale, 1.4, accuracy: 0.001)
    }

    func testSyncPermissionPanelAppliesMascotLayoutAndTailConfig() {
        let host = HUDLayoutHostSpy()
        host.mascotFrame = NSRect(x: 100, y: 100, width: 200, height: 200)
        let layout = makeLayout(host: host, scheduler: HUDSchedulerSpy())
        layout.config.contentSize = CGSize(width: 280, height: 80)

        layout.syncPermissionPanel()

        XCTAssertEqual(host.setPermissionFrames, [
            NSRect(x: 60, y: 340, width: 280, height: 80)
        ])
        XCTAssertEqual(layout.config.tailSide, .bottom)
        XCTAssertGreaterThan(layout.config.tailPercent, 0)
    }

    func testSyncPermissionPanelSkipsWhileExpandedPresentationIsActive() {
        let host = HUDLayoutHostSpy()
        host.isExpanded = true
        let layout = makeLayout(host: host, scheduler: HUDSchedulerSpy())

        layout.syncPermissionPanel()

        XCTAssertEqual(host.setPermissionFrames, [])
    }

    func testSyncPermissionPanelSkipsWhenMascotPermissionPanelMissing() {
        let host = HUDLayoutHostSpy()
        host.hasPermissionPanel = false
        let layout = makeLayout(host: host, scheduler: HUDSchedulerSpy())

        layout.syncPermissionPanel()

        XCTAssertEqual(host.setPermissionFrames, [])
    }

    func testSyncPermissionPanelSkipsWithoutMascot() {
        let host = HUDLayoutHostSpy()
        host.mascotFrame = nil
        let layout = makeLayout(host: host, scheduler: HUDSchedulerSpy())

        layout.syncPermissionPanel()

        XCTAssertEqual(host.setPermissionFrames, [])
    }

    // MARK: - Helpers

    private func makeLayout(host: HUDLayoutHostSpy, scheduler: HUDSchedulerSpy) -> MascotHUDLayout {
        MascotHUDLayout(
            host: host,
            preferences: testPreferences(),
            asyncScheduler: scheduler.schedule
        )
    }

    private func testPreferences() -> MascotOverlayPreferences {
        let suiteName = "MascotHUDLayoutTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }
        return MascotOverlayPreferences(defaults: defaults)
    }
}

@MainActor
private final class HUDLayoutHostSpy: MascotHUDLayoutHost {
    struct SetFrame: Equatable {
        let frame: NSRect
        let animated: Bool
    }

    struct RuntimeSync: Equatable {
        let side: CGFloat
        let origin: CGPoint
    }

    var mascotFrame: NSRect? = NSRect(x: 100, y: 120, width: 180, height: 180)
    var statsFrame: NSRect? = NSRect(x: 110, y: 304, width: 180, height: 32)
    var screenFrame = NSRect(x: 0, y: 0, width: 800, height: 600)
    var hasPermissionPanel = true
    var isExpanded = false
    var setMascotFrames: [SetFrame] = []
    var setPermissionFrames: [NSRect] = []
    var runtimeSyncs: [RuntimeSync] = []
    var debugInsetSyncCount = 0

    var mascotFrameForHUD: NSRect? { mascotFrame }
    var statsFrameForPermissionHUD: NSRect? { statsFrame }
    var hasMascotPermissionPanelForHUD: Bool { hasPermissionPanel }
    var isExpandedPresentationActiveForPermissionHUD: Bool { isExpanded }
    var permissionScreenFrameForHUD: NSRect { screenFrame }

    func setMascotFrameForHUD(_ frame: NSRect, animated: Bool) {
        setMascotFrames.append(SetFrame(frame: frame, animated: animated))
        mascotFrame = frame
    }

    func setPermissionPanelFrameForHUD(_ frame: NSRect) {
        setPermissionFrames.append(frame)
    }

    func syncMascotRuntimeAfterResize(side: CGFloat, origin: CGPoint) {
        runtimeSyncs.append(RuntimeSync(side: side, origin: origin))
    }

    func syncMascotDebugInsetsAfterResize() {
        debugInsetSyncCount += 1
    }
}

@MainActor
private final class HUDSchedulerSpy {
    private var actions: [@MainActor () -> Void] = []

    var pendingCount: Int {
        actions.count
    }

    func schedule(_ action: @escaping @MainActor () -> Void) {
        actions.append(action)
    }

    func runNext() {
        let action = actions.removeFirst()
        action()
    }
}

@MainActor
private final class HUDLiveResizeTransactionSpy {
    var runCount = 0

    func run(_ action: @escaping @MainActor () -> Void) {
        runCount += 1
        action()
    }
}
