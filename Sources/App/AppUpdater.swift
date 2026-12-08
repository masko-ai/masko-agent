import AppKit
import Foundation
import Sparkle

/// What the updater asks of Sparkle. The live driver wraps Sparkle's standard
/// controller; tests pass a fake, so no test ever starts Sparkle.
protocol AppUpdateDriver: AnyObject {
    var canCheckForUpdates: Bool { get }
    /// Sparkle's scheduled check (`SUScheduledCheckInterval`, hourly).
    /// Masko turns it on at every launch.
    var automaticallyChecksForUpdates: Bool { get set }
    /// Sparkle downloads a found update by itself and hands it to Masko
    /// ready to install. Masko turns it on at every launch.
    var automaticallyDownloadsUpdates: Bool { get set }
    /// Sparkle's window in front: a fresh check, or the update it already
    /// found. Only the menu bar's Check for updates asks for it.
    func checkForUpdates()
    /// A check that shows nothing: a found update downloads by itself.
    func checkForUpdatesInBackground()
}

/// What Masko is doing right now, read before a ready update installs and
/// restarts Masko.
struct AppUpdateMoment: Equatable {
    /// An agent waits for the person: a permission, a plan or a question.
    var requestWaiting = false
    /// A Masko panel or card has the keyboard, so the person may be typing
    /// in it.
    var typingInMasko = false

    /// Nothing the restart would interrupt: any update installs.
    var isQuiet: Bool { !requestWaiting && !typingInMasko }

    /// A critical update only waits for the agents' requests.
    var allowsCriticalInstall: Bool { !requestWaiting }
}

/// Starts a repeating tick and returns what stops it. The live one is a
/// main run loop `Timer`; tests fire the tick by hand.
typealias AppUpdateTickScheduler = (
    _ interval: TimeInterval,
    _ tick: @escaping @MainActor () -> Void
) -> () -> Void

/// Why a scheduled update needs the person, so Masko could not install it
/// silently. Reported, never shown.
struct AppUpdateNeedsPersonError: LocalizedError {
    let version: String
    let reason: String

    var errorDescription: String? {
        "Update \(version) cannot install silently: \(reason)"
    }
}

/// Masko's updates, observable for SwiftUI. Sparkle needs a valid code
/// signature, so unsigned builds have no driver and no updates.
///
/// Updates are silent: the person never clicks a button and is never asked.
/// Every launch turns Sparkle's automatic checks and downloads back on, in
/// case the person turned them off in Sparkle's window on an older Masko.
/// Sparkle checks hourly (`SUScheduledCheckInterval`), and Masko asks for a
/// background check 5 s after launch, every 15 minutes and when the Mac
/// wakes (`checkInBackground`), so a release reaches a running Masko within
/// about 15 minutes. A found update downloads by itself and Sparkle hands it
/// to Masko (`updateReady`), which installs it at the first quiet moment
/// (`AppUpdateMoment.isQuiet`, looked at once a minute): Sparkle installs
/// it and relaunches Masko. A critical update (the appcast's minimum
/// version) waits only for the agents' requests. Quitting Masko installs a
/// ready update too.
///
/// Sparkle's window never shows for a scheduled update
/// (`standardUserDriverShouldHandleShowingScheduledUpdate` returns false).
/// An update Sparkle cannot install by itself (an information-only one, or
/// one that needs an administrator's password) is reported as an
/// operational error (`updateNeedsPerson`), never shown in a window. One
/// Sparkle downloaded on an earlier run and resumes through its window also
/// lights the menu bar dot and "Update to X", whose click opens that window
/// on it, so a Masko that never quits is not stuck on it. Only the menu bar's
/// Check for updates opens Sparkle's window; while a ready update waits that
/// row reads "Update to X" and installs it now. The menu bar icon shows a
/// dot meanwhile.
///
/// Performance: Sparkle's hourly check, one background check request every
/// 15 minutes and on wake (skipped while an update is ready), and while a
/// ready update waits, a look at the moment once a minute (a few in-memory
/// reads, no network).
@Observable
final class AppUpdater: NSObject {
    /// How often a ready update looks for a quiet moment.
    static let quietCheckInterval: TimeInterval = 60
    /// How often Masko asks Sparkle for a background check, on top of
    /// Sparkle's own hourly one.
    static let backgroundCheckInterval: TimeInterval = 15 * 60

    /// False in unsigned builds, which have no updater.
    private(set) var isAvailable = false
    /// Non-nil while a downloaded update waits to install.
    private(set) var availableVersion: String?

    /// What Masko is doing now. Nil until the app wires it, and a ready
    /// update waits until then.
    @ObservationIgnored var currentMoment: (@MainActor () -> AppUpdateMoment)?

    @ObservationIgnored private var driver: (any AppUpdateDriver)?
    @ObservationIgnored private let track: (AnalyticsEvent, [String: Any]) -> Void
    @ObservationIgnored private let reportError: (Error, String, [String: Any]) -> Void
    @ObservationIgnored private let scheduleTick: AppUpdateTickScheduler
    @ObservationIgnored private let wakeNotifications: NotificationCenter

    /// The update Sparkle downloaded, with its install-and-relaunch block.
    private struct ReadyUpdate {
        let version: String
        let isCritical: Bool
        let install: () -> Void
    }

    @ObservationIgnored private var readyUpdate: ReadyUpdate?
    /// The ready update's install started (once per update, for analytics).
    @ObservationIgnored private var installStarted = false
    /// From the menu bar's Check for updates until Sparkle's check ends, so a
    /// version it finds is sent with `surface: manual`.
    @ObservationIgnored private var manualCheckPending = false
    /// Versions already reported as needing the person, once per run.
    @ObservationIgnored private var reportedNeedsPerson: Set<String> = []
    @ObservationIgnored private var stopQuietTick: (() -> Void)?
    @ObservationIgnored private var stopBackgroundTick: (() -> Void)?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    init(
        driver: (any AppUpdateDriver)?,
        track: @escaping (AnalyticsEvent, [String: Any]) -> Void = { event, properties in
            AnalyticsService.shared.track(event, properties: properties)
        },
        reportError: @escaping (Error, String, [String: Any]) -> Void = { error, operation, properties in
            AnalyticsService.shared.captureOperationalError(error, operation: operation, properties: properties)
        },
        scheduleTick: @escaping AppUpdateTickScheduler = AppUpdater.timerTick,
        wakeNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.track = track
        self.reportError = reportError
        self.scheduleTick = scheduleTick
        self.wakeNotifications = wakeNotifications
        super.init()
        if let driver { attach(driver) }
    }

    deinit {
        stopQuietTick?()
        stopBackgroundTick?()
        if let wakeObserver { wakeNotifications.removeObserver(wakeObserver) }
    }

    /// The live tick: a main run loop timer with some tolerance.
    nonisolated static func timerTick(
        interval: TimeInterval,
        tick: @escaping @MainActor () -> Void
    ) -> () -> Void {
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { tick() }
        }
        timer.tolerance = interval / 6
        return { timer.invalidate() }
    }

    /// The app's updater: Sparkle when the bundle is code-signed, none
    /// otherwise (an unsigned Sparkle fails loudly).
    static func live() -> AppUpdater {
        let updater = AppUpdater(driver: nil)
        guard isCodeSigned else { return updater }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: updater,
            userDriverDelegate: updater
        )
        updater.attach(SparkleUpdateDriver(controller: controller))
        return updater
    }

    /// Takes the driver and turns automatic checks and downloads on, every
    /// launch: an older Masko let the person untick them in Sparkle's
    /// window, and Sparkle keeps that choice in its defaults.
    private func attach(_ driver: any AppUpdateDriver) {
        self.driver = driver
        isAvailable = true
        driver.automaticallyChecksForUpdates = true
        driver.automaticallyDownloadsUpdates = true
    }

    var hasUpdate: Bool { availableVersion != nil }

    /// The menu bar's "Check for updates": Sparkle's check window, then its
    /// update window when there is one.
    func checkForUpdates() {
        manualCheckPending = true
        driver?.checkForUpdates()
    }

    /// A check found `version`: `desktop_update_available`, `manual` when
    /// the menu bar's Check for updates asked for it, else `automatic`.
    func foundUpdate(version: String) {
        track(.updateAvailable, [
            "from_version": Self.currentVersion,
            "to_version": version,
            "surface": manualCheckPending ? "manual" : "automatic",
        ])
        manualCheckPending = false
    }

    /// Sparkle's check ended, whatever it found: the next find is
    /// automatic unless the person asks again.
    func checkEnded() {
        manualCheckPending = false
    }

    /// "Update to X" in the menu bar: a ready
    /// update installs right away and Masko restarts. With nothing ready it
    /// is the menu bar's Check for updates.
    @MainActor
    func installUpdate(surface: String) {
        track(.updateBannerClicked, [
            "from_version": Self.currentVersion,
            "to_version": availableVersion ?? "unknown",
            "surface": surface,
        ])
        if let readyUpdate {
            startInstall(readyUpdate, trigger: surface)
        } else {
            checkForUpdates()
        }
    }

    // MARK: - Checking often

    /// A background check, unless Sparkle is busy or an update is already
    /// ready. Returns whether it asked Sparkle.
    @discardableResult
    func checkInBackground() -> Bool {
        guard let driver, driver.canCheckForUpdates, readyUpdate == nil else { return false }
        driver.checkForUpdatesInBackground()
        return true
    }

    /// Every 15 minutes and on every wake, a background check. Runs once
    /// after launch; a second call does nothing. Unsigned builds skip it.
    @MainActor
    func startBackgroundChecks() {
        guard driver != nil, stopBackgroundTick == nil else { return }
        stopBackgroundTick = scheduleTick(Self.backgroundCheckInterval) { [weak self] in
            _ = self?.checkInBackground()
        }
        wakeObserver = wakeNotifications.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.checkInBackground() }
        }
    }

    // MARK: - Installing at a quiet moment

    /// Sparkle downloaded an update and will install it when Masko quits.
    /// Masko installs it sooner: now if the moment is quiet, otherwise at
    /// the first quiet moment, looked at once a minute.
    @MainActor
    func updateReady(version: String, isCritical: Bool, install: @escaping () -> Void) {
        if readyUpdate?.version != version { installStarted = false }
        readyUpdate = ReadyUpdate(version: version, isCritical: isCritical, install: install)
        availableVersion = version
        if !installIfQuiet() {
            startQuietChecks()
        }
    }

    /// Installs the ready update when the moment allows it. Returns whether
    /// the install started. Runs when the update becomes ready and once a
    /// minute after that.
    @MainActor
    @discardableResult
    func installIfQuiet() -> Bool {
        guard let readyUpdate, !installStarted, let moment = currentMoment?() else { return false }
        let allowed = readyUpdate.isCritical ? moment.allowsCriticalInstall : moment.isQuiet
        guard allowed else { return false }
        startInstall(readyUpdate, trigger: readyUpdate.isCritical ? "critical" : "automatic")
        return true
    }

    /// Hands the install to Sparkle, which quits and relaunches Masko. The
    /// event fires once per update; a second click runs Sparkle's block
    /// again, which Sparkle allows.
    @MainActor
    private func startInstall(_ update: ReadyUpdate, trigger: String) {
        stopQuietChecks()
        if !installStarted {
            installStarted = true
            track(.updateInstallStarted, [
                "from_version": Self.currentVersion,
                "to_version": update.version,
                "trigger": trigger,
            ])
        }
        update.install()
    }

    @MainActor
    private func startQuietChecks() {
        guard stopQuietTick == nil else { return }
        stopQuietTick = scheduleTick(Self.quietCheckInterval) { [weak self] in
            _ = self?.installIfQuiet()
        }
    }

    private func stopQuietChecks() {
        stopQuietTick?()
        stopQuietTick = nil
    }

    // MARK: - Sparkle's answers

    /// A check found nothing newer, or the person skipped the version in
    /// Sparkle's window after a manual check.
    @MainActor
    func updateGone() {
        availableVersion = nil
        readyUpdate = nil
        stopQuietChecks()
    }

    /// Sparkle found a scheduled update it cannot install by itself and
    /// would have shown its window. Masko shows nothing and reports it, once
    /// per version and run; the menu bar's Check for updates still reaches
    /// it.
    func updateNeedsPerson(version: String, reason: String) {
        // Downloaded (or half installed) on an earlier run: Sparkle resumes
        // it through its window, never through `willInstallUpdateOnQuit`, so
        // it would wait silently forever on a Masko that never quits. The
        // menu bar shows the dot and "Update to X", whose click opens
        // Sparkle's window on the ready update (Install and Relaunch).
        if Self.waitsOnlyForInstall(reason: reason), readyUpdate == nil {
            availableVersion = version
        }
        guard reportedNeedsPerson.insert(version).inserted else { return }
        reportError(
            AppUpdateNeedsPersonError(version: version, reason: reason),
            "app_update_needs_person",
            [
                "from_version": Self.currentVersion,
                "to_version": version,
                "reason": reason,
            ]
        )
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    /// Check if the running app bundle has a valid code signature.
    private static var isCodeSigned: Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess,
              let code else { return false }
        return SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess
    }
}

// MARK: - SPUUpdaterDelegate

extension AppUpdater: SPUUpdaterDelegate {
    /// A check found a newer version. Sparkle now downloads it and hands it
    /// to Masko once it is ready (`updateReady`).
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        foundUpdate(version: item.displayVersionString)
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        checkEnded()
        Task { @MainActor in self.updateGone() }
    }

    /// Every check ends here, an aborted one too.
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        checkEnded()
    }

    /// Sparkle downloaded an update and would install it when Masko quits.
    /// Masko keeps the install block and installs at a quiet moment instead.
    /// Returning true holds Sparkle's update cycle until then; quitting
    /// still installs.
    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        let isCritical = item.isCriticalUpdate
        Task { @MainActor in
            self.updateReady(version: version, isCritical: isCritical) {
                // Sparkle quits Masko to install: app_will_terminate reads update.
                AppDelegate.terminationSource = .update
                immediateInstallHandler()
            }
        }
        return true
    }

    /// Skip This Version in Sparkle's window (only after a manual check):
    /// the menu bar goes quiet until a newer release.
    func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard choice == .skip else { return }
        Task { @MainActor in self.updateGone() }
    }
}

// MARK: - SPUStandardUserDriverDelegate (no window for scheduled updates)

extension AppUpdater: SPUStandardUserDriverDelegate {
    /// Needed for Sparkle to ask `standardUserDriverShouldHandleShowingScheduledUpdate`.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Sparkle never shows its window for a scheduled update.
    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }

    /// Called when Sparkle would show an update. A scheduled one reaches the
    /// standard user driver only when Sparkle cannot install it by itself;
    /// Masko does not show it and reports why. A manual check shows Sparkle's
    /// window as usual.
    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate, !state.userInitiated else { return }
        updateNeedsPerson(
            version: update.displayVersionString,
            reason: Self.needsPersonReason(
                informationOnly: update.isInformationOnlyUpdate,
                stage: state.stage
            )
        )
    }

    /// The update is on the Mac and only needs the person's Install click.
    static func waitsOnlyForInstall(reason: String) -> Bool {
        reason == "downloaded" || reason == "installing"
    }

    static func needsPersonReason(informationOnly: Bool, stage: SPUUserUpdateStage) -> String {
        if informationOnly { return "information_only" }
        switch stage {
        case .notDownloaded: return "not_downloaded"
        case .downloaded: return "downloaded"
        case .installing: return "installing"
        @unknown default: return "unknown"
        }
    }
}

// MARK: - Sparkle driver

/// Sparkle's standard controller behind `AppUpdateDriver`.
private final class SparkleUpdateDriver: AppUpdateDriver {
    private let controller: SPUStandardUpdaterController

    init(controller: SPUStandardUpdaterController) {
        self.controller = controller
    }

    var canCheckForUpdates: Bool { controller.updater.canCheckForUpdates }

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { controller.updater.automaticallyDownloadsUpdates }
        set { controller.updater.automaticallyDownloadsUpdates = newValue }
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    func checkForUpdatesInBackground() {
        controller.updater.checkForUpdatesInBackground()
    }
}
