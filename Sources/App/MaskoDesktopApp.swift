import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The app's stores, its runtime start and its masko:// links. Created
    /// with the delegate, so it exists before the menu bar scene reads it.
    let controller = DesktopAppController()

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Menu bar only (`LSUIElement`): no Dock icon and no app menu.
        // UserDefaults access via `UserDefaults.app`'s static initializer
        // (see `Prefs.swift`) so they're in place before anything reads them.
        NSApp.setActivationPolicy(.accessory)
        BundledFonts.registerBundledFonts()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        TrafficCapture.prepareStorage()
        // App icon is set via CFBundleIconFile=AppIcon in Info.plist.
        // Do NOT set NSApp.applicationIconImage -- it overrides the .icns.

        // Line-buffer stdout so `print(...)` flushes each line. Default is
        // block-buffered when stdout isn't a TTY, which hides log output
        // when running under `... > log.txt` redirection in tests.
        setvbuf(stdout, nil, _IOLBF, 0)

        MaskoDeveloperTimeline.shared.emit(
            .runtimeStarted,
            source: "desktop-runtime",
            details: [
                "version": .string(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"),
                "build": .string(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown")
            ]
        )

        #if DEBUG
        PerfMonitor.shared.start()
        #endif

        TerminationSignalCleanup.install()

        AnalyticsService.shared.start()
        CrashDiagnosticsService.shared.startCurrentRun(sessionId: AnalyticsService.shared.sessionId)

        // Before the hooks are refreshed and the transcripts are followed:
        // both go by the registered Claude accounts.
        let carriedAccounts = ClaudeAccountRegistry.adoptFromMaskoForMac()
        if carriedAccounts > 0 {
            AnalyticsService.shared.track(.claudeAccountsCarried, properties: ["accounts": carriedAccounts, "found": "settings"])
        }
        let carriedFolders = ClaudeAccountRegistry.adoptFoldersStillOnMaskoForMac {
            HookInstaller.isRegistered(agent: HookInstaller.claude)
        }
        if !carriedFolders.isEmpty {
            AnalyticsService.shared.track(.claudeAccountsCarried, properties: ["accounts": carriedFolders.count, "found": "leftover_hooks"])
        }

        // Keep the hooks of connected agents in sync with the current app.
        // A launch never connects an agent: that is the person's click.
        DispatchQueue.global(qos: .utility).async {
            do {
                if try HookInstaller.syncLaunchHooks() {
                    AnalyticsService.shared.track(.hookReinstallAttempted)
                }
            } catch {
                print("[masko-agent] Hook reinstall failed: \(error)")
            }
        }

        // Send the launch heartbeat from the cached signed-in identity, then
        // refresh the profile in the background and re-link analytics if the
        // server returns fresher account data.
        if let userId = AuthService.shared.userId {
            AnalyticsService.shared.linkToUser(userId: userId)
        }
        AnalyticsService.shared.track(.appLaunched, properties: ["session_id": AnalyticsService.shared.sessionId])
        AnalyticsService.shared.trackDailyActiveIfNeeded()
        AnalyticsService.shared.flush()

        // The agents, the mascot and the local server start at launch, with
        // or without a Masko account.
        Task { @MainActor [controller] in
            await controller.startApplicationRuntimeIfNeeded()
        }
    }

    /// Why Masko quits, sent with `app_will_terminate`. The menu bar's Quit
    /// and an update's install set it just before they quit; anything else
    /// stays `system`.
    static var terminationSource: AppTerminationSource = .system

    /// Quits Masko, naming why for `app_will_terminate`.
    static func quit(_ source: AppTerminationSource) {
        terminationSource = source
        NSApplication.shared.terminate(nil)
    }

    /// masko:// links: "Add to Mac", the sign-in callback and older install
    /// links. With no window scene, macOS hands every URL to the delegate.
    func application(_ application: NSApplication, open urls: [URL]) {
        let safeURLs = urls.map(Self.sanitizedURLForLog).joined(separator: ", ")
        print("[masko-agent] AppDelegate.open received \(urls.count) URL(s): \(safeURLs)")
        for url in urls {
            controller.handleMaskoURL(url)
        }
    }

    nonisolated static func sanitizedURLForLog(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return "\(url.scheme ?? "nil")://\(url.host ?? "nil")\(url.path)"
        }
        components.queryItems = components.queryItems?.map { item in
            switch item.name {
            case "token", "state", "code":
                return URLQueryItem(name: item.name, value: "[redacted]")
            default:
                return item
            }
        }
        return components.string ?? "\(url.scheme ?? "nil")://\(url.host ?? "nil")\(url.path)"
    }

    func applicationWillTerminate(_ notification: Notification) {
        MaskoDeveloperTimeline.shared.emit(.runtimeStopping, source: "desktop-runtime")
        AnalyticsService.shared.track(
            .dashboardWindowEvent,
            properties: AppTerminationAnalytics.willTerminate(source: Self.terminationSource)
        )
        CrashDiagnosticsService.shared.markCleanExit()
        // Close out the session so duration is derivable (best-effort flush).
        AnalyticsService.shared.trackSessionEnd()
        // Keep hook registrations across normal quits; hook-sender health
        // checks the server before blocking permission hooks. Remove only the
        // runtime port file owned by this process so a relaunching app is not
        // disconnected by the previous process's termination callback.
        LocalServer.removeRuntimePortFileIfOwnedByCurrentProcess()
        controller.appStore.sessionStore.savePendingChanges()
        MaskoDeveloperTimeline.shared.flush()
    }
}

/// `kill`, `pkill` and a logout end the process with SIGTERM, without
/// `applicationWillTerminate`. The port file then stayed behind, and every
/// agent hook probed a Masko that was gone (481 ms per event). This removes
/// the file first, then lets the signal end the process as it always did.
enum TerminationSignalCleanup {
    private static var sources: [DispatchSourceSignal] = []

    static func install() {
        guard sources.isEmpty else { return }
        // Not the main queue: a hung main thread must stay killable.
        let queue = DispatchQueue.global(qos: .userInitiated)
        for signalNumber in [SIGTERM, SIGINT] {
            // A handler that does nothing, not SIG_IGN: an ignored signal
            // stays ignored in every program Masko starts, a caught one is
            // reset for them. The source below still sees each signal.
            signal(signalNumber) { _ in }
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: queue)
            source.setEventHandler {
                LocalServer.removeRuntimePortFileIfOwnedByCurrentProcess()
                signal(signalNumber, SIG_DFL)
                kill(getpid(), signalNumber)
            }
            source.resume()
            sources.append(source)
        }
    }
}

/// Why Masko quits: the `source` of `app_will_terminate`.
enum AppTerminationSource: String, CaseIterable {
    /// The menu bar's Quit.
    case menuBar = "menu_bar"
    /// An update installs and restarts Masko.
    case update
    /// Anything else: logging out, a restart, a quit from Activity Monitor.
    case system
}

/// `app_will_terminate`, still sent as `desktop_dashboard_window_event` so
/// the existing funnel keeps reading it. Pure.
enum AppTerminationAnalytics {
    static func willTerminate(source: AppTerminationSource) -> [String: Any] {
        ["action": "app_will_terminate", "source": source.rawValue]
    }
}

@main
struct MaskoDesktopApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // The menu bar is the app's only scene: Masko has no window.
        MenuBarExtra {
            MenuBarView()
                .environment(appDelegate.controller.appStore)
                .environment(appDelegate.controller.overlayManager)
                .environment(appDelegate.controller.appUpdater)
        } label: {
            MenuBarLabel(appUpdater: appDelegate.controller.appUpdater)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// The menu bar icon: the Masko logo, with an orange dot while an update
/// waits. Drawn into one image, because a menu-style menu bar item shows
/// only its label's image.
private struct MenuBarLabel: View {
    let appUpdater: AppUpdater

    var body: some View {
        if let image = MenuBarIcon.image(showsDot: appUpdater.hasUpdate) {
            Image(nsImage: image)
        } else {
            Image(systemName: appUpdater.hasUpdate ? "bell.badge" : "bell")
        }
    }
}

enum MenuBarIcon {
    /// Performance: one file read per process, one small draw per change.
    private static let logo: NSImage? = Bundle.module
        .url(forResource: "logo", withExtension: "png", subdirectory: "Images")
        .flatMap(NSImage.init(contentsOf:))

    static func image(showsDot: Bool) -> NSImage? {
        guard let logo else { return nil }
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            logo.draw(in: rect)
            if showsDot {
                NSColor(Constants.orangePrimary).setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.maxX - 6, y: rect.maxY - 6, width: 6, height: 6)).fill()
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}
