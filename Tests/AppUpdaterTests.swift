import AppKit
import Foundation
import Sparkle
import Testing
@testable import masko

/// The updater with a fake Sparkle: automatic checks and downloads are
/// forced on, Sparkle's window never shows for a scheduled update, Masko
/// checks in the background every 15 minutes and on wake, and a ready update
/// installs at a quiet moment (a critical one as soon as no request waits)
/// with nothing shown. No test starts Sparkle or a real timer.
@Suite("App updater")
@MainActor
struct AppUpdaterTests {
    private final class FakeDriver: AppUpdateDriver {
        var canCheckForUpdates = true
        var automaticallyChecksForUpdates = false
        var automaticallyDownloadsUpdates = false
        var foregroundChecks = 0
        var backgroundChecks = 0

        func checkForUpdates() { foregroundChecks += 1 }
        func checkForUpdatesInBackground() { backgroundChecks += 1 }
    }

    private final class Counter {
        var value = 0
    }

    /// What Masko is doing, changed by a test between ticks.
    private final class Moment {
        var value: AppUpdateMoment
        init(_ value: AppUpdateMoment) { self.value = value }
    }

    private final class Recorder {
        var events: [(AnalyticsEvent, [String: Any])] = []
        var errors: [(Error, String, [String: Any])] = []

        func events(_ event: AnalyticsEvent) -> [[String: Any]] {
            events.filter { $0.0 == event }.map(\.1)
        }
    }

    /// Ticks a test fires by hand, keyed by interval.
    private final class Ticks {
        private(set) var scheduled: [(interval: TimeInterval, tick: @MainActor () -> Void)] = []
        private var live: Set<Int> = []

        var scheduler: AppUpdateTickScheduler {
            { [self] interval, tick in
                let index = scheduled.count
                scheduled.append((interval, tick))
                live.insert(index)
                return { [self] in _ = live.remove(index) }
            }
        }

        func isRunning(_ interval: TimeInterval) -> Bool {
            scheduled.indices.contains { live.contains($0) && scheduled[$0].interval == interval }
        }

        @MainActor
        func fire(_ interval: TimeInterval) {
            for index in scheduled.indices where live.contains(index) && scheduled[index].interval == interval {
                scheduled[index].tick()
            }
        }
    }

    private static let quiet = AppUpdateMoment()
    private static let typing = AppUpdateMoment(typingInMasko: true)

    /// The moment is busy by default (someone types in a Masko panel), so a
    /// ready update waits unless a test says otherwise.
    private func makeUpdater(
        driver: FakeDriver? = FakeDriver(),
        moment: Moment = Moment(AppUpdaterTests.typing),
        recorder: Recorder = Recorder(),
        ticks: Ticks = Ticks(),
        wake: NotificationCenter = NotificationCenter()
    ) -> AppUpdater {
        let updater = AppUpdater(
            driver: driver,
            track: { recorder.events.append(($0, $1)) },
            reportError: { recorder.errors.append(($0, $1, $2)) },
            scheduleTick: ticks.scheduler,
            wakeNotifications: wake
        )
        updater.currentMoment = { moment.value }
        return updater
    }

    // MARK: Always automatic, never a window

    @Test("attaching Sparkle turns automatic checks and downloads back on")
    func automaticSettingsForcedOn() {
        let driver = FakeDriver()
        let updater = makeUpdater(driver: driver)
        #expect(updater.isAvailable)
        #expect(driver.automaticallyChecksForUpdates, "a person who unticked it on an older Masko gets it back")
        #expect(driver.automaticallyDownloadsUpdates)
    }

    @Test("Sparkle never shows its window for a scheduled update")
    func scheduledUpdateNeverShown() {
        let updater = makeUpdater()
        let item = SUAppcastItem.empty()
        #expect(updater.supportsGentleScheduledUpdateReminders, "needed for Sparkle to ask")
        #expect(!updater.standardUserDriverShouldHandleShowingScheduledUpdate(item, andInImmediateFocus: true))
        #expect(!updater.standardUserDriverShouldHandleShowingScheduledUpdate(item, andInImmediateFocus: false))
    }

    @Test("an update Sparkle cannot install alone is reported once, never shown")
    func needsPersonIsReported() {
        let driver = FakeDriver()
        let recorder = Recorder()
        let updater = makeUpdater(driver: driver, recorder: recorder)

        updater.updateNeedsPerson(version: "0.40.0", reason: "information_only")
        updater.updateNeedsPerson(version: "0.40.0", reason: "information_only")
        updater.updateNeedsPerson(version: "0.40.1", reason: "not_downloaded")

        #expect(recorder.errors.map(\.1) == ["app_update_needs_person", "app_update_needs_person"])
        #expect(recorder.errors.map { $0.2["to_version"] as? String } == ["0.40.0", "0.40.1"])
        #expect(recorder.errors.first?.2["reason"] as? String == "information_only")
        #expect(driver.foregroundChecks == 0, "no Sparkle window")
        #expect(!updater.hasUpdate, "nothing to install, so the menu bar keeps Check for updates")
    }

    @Test("an update downloaded on an earlier run lights the menu bar, and its click opens Sparkle on it")
    func downloadedEarlierShowsInMenuBar() {
        let driver = FakeDriver()
        let recorder = Recorder()
        let updater = makeUpdater(driver: driver, recorder: recorder)

        updater.updateNeedsPerson(version: "0.40.1", reason: "downloaded")
        updater.updateNeedsPerson(version: "0.40.1", reason: "downloaded")

        #expect(recorder.errors.count == 1, "reported once")
        #expect(updater.hasUpdate, "the dot, not a silent wait forever")
        #expect(updater.availableVersion == "0.40.1")
        #expect(driver.foregroundChecks == 0, "no window until the person clicks")

        updater.installUpdate(surface: "menu_bar")
        #expect(driver.foregroundChecks == 1, "Sparkle's window on the ready update")

        updater.updateGone()
        #expect(!updater.hasUpdate)
    }

    @Test("the reported reason names what Sparkle could not do")
    func needsPersonReasons() {
        #expect(AppUpdater.needsPersonReason(informationOnly: true, stage: .downloaded) == "information_only")
        #expect(AppUpdater.needsPersonReason(informationOnly: false, stage: .notDownloaded) == "not_downloaded")
        #expect(AppUpdater.needsPersonReason(informationOnly: false, stage: .downloaded) == "downloaded")
        #expect(AppUpdater.needsPersonReason(informationOnly: false, stage: .installing) == "installing")
    }

    // MARK: Checking often

    @Test("the launch check runs unless Sparkle is busy")
    func launchCheck() {
        let driver = FakeDriver()
        let updater = makeUpdater(driver: driver)

        #expect(updater.checkInBackground())
        #expect(driver.backgroundChecks == 1)

        driver.canCheckForUpdates = false
        #expect(!updater.checkInBackground(), "never while Sparkle is busy with a session")
        #expect(driver.backgroundChecks == 1)
    }

    @Test("an unsigned build has no updater and checks nothing")
    func unsignedBuild() {
        let ticks = Ticks()
        let updater = makeUpdater(driver: nil, ticks: ticks)
        #expect(!updater.isAvailable)
        #expect(!updater.checkInBackground())
        updater.startBackgroundChecks()
        #expect(ticks.scheduled.isEmpty)
    }

    @Test("a background check every 15 minutes, only when Sparkle can check and nothing is ready")
    func fifteenMinuteChecks() {
        let driver = FakeDriver()
        let ticks = Ticks()
        let updater = makeUpdater(driver: driver, ticks: ticks)

        updater.startBackgroundChecks()
        updater.startBackgroundChecks()
        #expect(AppUpdater.backgroundCheckInterval == 15 * 60)
        #expect(ticks.scheduled.map(\.interval) == [15 * 60], "one tick, however often it starts")

        ticks.fire(AppUpdater.backgroundCheckInterval)
        #expect(driver.backgroundChecks == 1)

        driver.canCheckForUpdates = false
        ticks.fire(AppUpdater.backgroundCheckInterval)
        #expect(driver.backgroundChecks == 1, "Sparkle is busy")

        driver.canCheckForUpdates = true
        updater.updateReady(version: "0.40.0", isCritical: false) {}
        ticks.fire(AppUpdater.backgroundCheckInterval)
        #expect(driver.backgroundChecks == 1, "an update is already ready")
    }

    @Test("waking the Mac asks for a background check")
    func wakeCheck() async {
        let driver = FakeDriver()
        let wake = NotificationCenter()
        let updater = makeUpdater(driver: driver, wake: wake)

        wake.post(name: NSWorkspace.didWakeNotification, object: nil)
        await Task.yield()
        #expect(driver.backgroundChecks == 0, "not observed before the checks start")

        updater.startBackgroundChecks()
        wake.post(name: NSWorkspace.didWakeNotification, object: nil)
        for _ in 0..<20 where driver.backgroundChecks == 0 {
            await Task.yield()
        }
        #expect(driver.backgroundChecks == 1)
        withExtendedLifetime(updater) {}
    }

    // MARK: Found versions

    @Test("a version found after Check for updates is manual, any other is automatic")
    func foundUpdateSurface() {
        let driver = FakeDriver()
        let recorder = Recorder()
        let updater = makeUpdater(driver: driver, recorder: recorder)

        updater.foundUpdate(version: "0.40.0")
        updater.checkForUpdates()
        #expect(driver.foregroundChecks == 1)
        updater.foundUpdate(version: "0.40.1")
        updater.foundUpdate(version: "0.40.2")
        updater.checkForUpdates()
        updater.checkEnded()
        updater.foundUpdate(version: "0.40.3")

        let found = recorder.events(.updateAvailable)
        #expect(found.map { $0["surface"] as? String } == ["automatic", "manual", "automatic", "automatic"])
        #expect(found.map { $0["to_version"] as? String } == ["0.40.0", "0.40.1", "0.40.2", "0.40.3"])
    }

    // MARK: Installing at a quiet moment

    @Test("a ready update installs right away at a quiet moment, with nothing shown")
    func readyInstallsWhenQuiet() {
        let driver = FakeDriver()
        let recorder = Recorder()
        let ticks = Ticks()
        let updater = makeUpdater(driver: driver, moment: Moment(Self.quiet), recorder: recorder, ticks: ticks)
        let installs = Counter()

        updater.updateReady(version: "0.40.0", isCritical: false) { installs.value += 1 }

        #expect(installs.value == 1)
        #expect(driver.foregroundChecks == 0, "no Sparkle window")
        #expect(recorder.events.map(\.0) == [.updateInstallStarted], "no click, no banner, only the install")
        let started = recorder.events(.updateInstallStarted)
        #expect(started.first?["to_version"] as? String == "0.40.0")
        #expect(started.first?["trigger"] as? String == "automatic")
        #expect(started.first?["from_version"] as? String == AppUpdater.currentVersion)
        #expect(!ticks.isRunning(AppUpdater.quietCheckInterval), "no quiet tick needed")
    }

    @Test("a waiting update adds nothing to the quick actions dial")
    func dialStaysTheSame() {
        let appStore = AppStore()
        let updater = makeUpdater()
        updater.updateReady(version: "0.40.0", isCritical: false) {}

        #expect(appStore.buildAppMenuItems() == [.sessions, .connectMenu, .changeMascot, .snoozeMenu, .sizeMenu])
    }

    @Test("a ready update waits while a request or typing is going on, then installs on the minute tick")
    func readyWaitsUntilQuiet() {
        let moment = Moment(AppUpdateMoment(requestWaiting: true))
        let recorder = Recorder()
        let ticks = Ticks()
        let updater = makeUpdater(moment: moment, recorder: recorder, ticks: ticks)
        let installs = Counter()

        updater.updateReady(version: "0.40.0", isCritical: false) { installs.value += 1 }
        #expect(installs.value == 0)
        #expect(updater.availableVersion == "0.40.0", "the menu bar offers Update to 0.40.0 meanwhile")
        #expect(ticks.isRunning(AppUpdater.quietCheckInterval))

        moment.value = AppUpdateMoment(typingInMasko: true)
        ticks.fire(AppUpdater.quietCheckInterval)
        #expect(installs.value == 0)
        #expect(recorder.events(.updateInstallStarted).isEmpty)

        moment.value = Self.quiet
        ticks.fire(AppUpdater.quietCheckInterval)
        #expect(installs.value == 1)
        #expect(recorder.events(.updateInstallStarted).first?["trigger"] as? String == "automatic")
        #expect(!ticks.isRunning(AppUpdater.quietCheckInterval), "the tick stops once it installs")
    }

    @Test("a ready update waits until the app wires the moment")
    func readyWaitsForTheMoment() {
        let updater = makeUpdater()
        updater.currentMoment = nil
        let installs = Counter()

        updater.updateReady(version: "0.40.0", isCritical: false) { installs.value += 1 }
        #expect(installs.value == 0)

        updater.currentMoment = { Self.quiet }
        #expect(updater.installIfQuiet())
        #expect(installs.value == 1)
    }

    @Test("a critical update ignores typing but waits for a request")
    func criticalWaitsOnlyForRequests() {
        let moment = Moment(AppUpdateMoment(requestWaiting: true, typingInMasko: true))
        let recorder = Recorder()
        let updater = makeUpdater(moment: moment, recorder: recorder)
        let installs = Counter()

        updater.updateReady(version: "0.40.0", isCritical: true) { installs.value += 1 }
        #expect(installs.value == 0, "an agent waits for the person")

        moment.value = AppUpdateMoment(typingInMasko: true)
        #expect(updater.installIfQuiet())
        #expect(installs.value == 1)
        #expect(recorder.events(.updateInstallStarted).first?["trigger"] as? String == "critical")
    }

    // MARK: The menu bar row, skipping

    @Test("Update to X in the menu bar installs the ready update right away")
    func menuBarUsesTheReadyBlock() {
        let driver = FakeDriver()
        let recorder = Recorder()
        let updater = makeUpdater(driver: driver, recorder: recorder)
        let installs = Counter()
        updater.updateReady(version: "0.40.0", isCritical: false) { installs.value += 1 }

        updater.installUpdate(surface: "menu_bar")

        #expect(installs.value == 1)
        #expect(driver.foregroundChecks == 0, "no Sparkle window: the update is already downloaded")
        #expect(recorder.events(.updateBannerClicked).first?["surface"] as? String == "menu_bar")
        #expect(recorder.events(.updateInstallStarted).first?["trigger"] as? String == "menu_bar")
    }

    @Test("the install event fires once per update")
    func installEventOnce() {
        let moment = Moment(Self.typing)
        let recorder = Recorder()
        let updater = makeUpdater(moment: moment, recorder: recorder)
        let installs = Counter()
        updater.updateReady(version: "0.40.0", isCritical: false) { installs.value += 1 }

        updater.installUpdate(surface: "menu_bar")
        updater.installUpdate(surface: "menu_bar")
        moment.value = Self.quiet
        #expect(!updater.installIfQuiet(), "the tick does not start it again")

        #expect(installs.value == 2, "a second click runs Sparkle's block again, which Sparkle allows")
        #expect(recorder.events(.updateInstallStarted).count == 1)
        #expect(recorder.events(.updateBannerClicked).count == 2)
    }

    @Test("with nothing ready, the row is the manual check")
    func rowWithoutReadyUpdateChecks() {
        let driver = FakeDriver()
        let recorder = Recorder()
        let updater = makeUpdater(driver: driver, recorder: recorder)

        updater.installUpdate(surface: "menu_bar")

        #expect(driver.foregroundChecks == 1)
        #expect(recorder.events(.updateInstallStarted).isEmpty)
        updater.foundUpdate(version: "0.40.0")
        #expect(recorder.events(.updateAvailable).first?["surface"] as? String == "manual")
    }

    @Test("no update or a skipped version drops the ready update and its tick")
    func updateGone() {
        let moment = Moment(Self.typing)
        let ticks = Ticks()
        let updater = makeUpdater(moment: moment, ticks: ticks)
        let installs = Counter()
        updater.updateReady(version: "0.40.0", isCritical: false) { installs.value += 1 }
        #expect(updater.hasUpdate)

        updater.updateGone()
        #expect(!updater.hasUpdate)
        #expect(!ticks.isRunning(AppUpdater.quietCheckInterval))

        moment.value = Self.quiet
        #expect(!updater.installIfQuiet())
        #expect(installs.value == 0)
    }

    // MARK: The moment

    @Test("quiet means no request and nobody typing; critical only needs no request")
    func momentRules() {
        #expect(AppUpdateMoment().isQuiet)
        #expect(!AppUpdateMoment(requestWaiting: true).isQuiet)
        #expect(!AppUpdateMoment(typingInMasko: true).isQuiet)
        #expect(AppUpdateMoment(typingInMasko: true).allowsCriticalInstall)
        #expect(!AppUpdateMoment(requestWaiting: true).allowsCriticalInstall)
    }
}
