import SwiftUI
import AppKit

/// The menu bar menu, a native macOS menu: Show mascot, Mute, Open at
/// login, Share anonymous usage, Skip or Replay the tour, the masko.ai and
/// GitHub links, Connect agents, Check for updates (Update to a version
/// while one waits) and Quit, plus "Allow keyboard shortcuts"
/// while macOS has not granted Accessibility. Every other action lives in
/// the quick actions dial around the mascot (double tap, or a right-click
/// on it).
struct MenuBarView: View {
    @Environment(AppStore.self) var appStore
    @Environment(OverlayManager.self) var overlayManager
    @Environment(AppUpdater.self) var appUpdater
    @State private var sound = SoundPreference.shared
    @State private var loginItem = LoginItemController.shared
    @State private var shareUsage = AnalyticsService.shared.isEnabled

    var body: some View {
        Toggle("Show mascot", isOn: showMascotBinding)

        Toggle("Mute", isOn: muteBinding)

        Toggle("Open at login", isOn: loginItemBinding)
            .onAppear {
                loginItem.refresh()
                appStore.agentConnections.refresh()
                if appStore.isReady { appStore.hotkeyManager.refreshAccessibilityGrant() }
            }

        // Anonymous usage analytics (PostHog). Off stops all capture at once.
        // MASKO_AGENT_ANALYTICS=0 turns it off for good, so the switch is
        // then shown off and greyed out.
        Toggle("Share anonymous usage", isOn: shareUsageBinding)
            .disabled(AnalyticsService.disabledByEnvironment)
            .onAppear { shareUsage = AnalyticsService.shared.isEnabled }

        if !appStore.hotkeyManager.accessibilityGranted {
            // The global shortcuts (double tap, request card shortcuts,
            // show or hide) need Accessibility; this is the only place
            // that asks for it.
            Button("Allow keyboard shortcuts…") {
                appStore.hotkeyManager.requestAccessibilityPermission()
            }
        }

        if appStore.firstLaunchTour != nil {
            Button("Skip the tour") {
                AnalyticsService.shared.track(.menuBarLinkClicked, properties: ["link": "skip_tour"])
                appStore.firstLaunchTour?.skip()
            }
        } else if appStore.canReplayFirstLaunchTour {
            Button("Replay the tour") {
                AnalyticsService.shared.track(.menuBarLinkClicked, properties: ["link": "replay_tour"])
                appStore.replayFirstLaunchTour()
            }
        }
        if appStore.canPlayWhatsNew {
            Button("What's new") {
                AnalyticsService.shared.track(.menuBarLinkClicked, properties: ["link": "whats_new"])
                appStore.playWhatsNew()
            }
        }
        // The two links the tour ends on, always here.
        Button("Make your own mascot…") {
            AnalyticsService.shared.track(.menuBarLinkClicked, properties: ["link": "own_mascot"])
            NSWorkspace.shared.open(FirstLaunchTour.ownMascotPage)
        }
        Button("Masko Agent on GitHub…") {
            AnalyticsService.shared.track(.menuBarLinkClicked, properties: ["link": "github"])
            NSWorkspace.shared.open(FirstLaunchTour.githubPage)
        }

        Divider()

        AgentConnectionsMenu()

        Divider()

        if let version = appUpdater.availableVersion {
            Button("Update to \(version)…") {
                appUpdater.installUpdate(surface: "menu_bar")
            }
        } else {
            Button("Check for updates…") {
                appUpdater.checkForUpdates()
            }
        }

        Divider()

        Button("Quit \(AppIdentity.productName)") {
            AppDelegate.quit(.menuBar)
        }
        .keyboardShortcut("q")
    }

    /// On while the mascot is on the desk: off when it is turned off or
    /// snoozed. Turning it on ends a snooze.
    private var showMascotBinding: Binding<Bool> {
        Binding(
            get: { MenuBarMascotState.isShown(enabled: overlayManager.isOverlayEnabled, snoozed: overlayManager.isSnoozed) },
            set: { show in
                if show {
                    appStore.showMascotOverlay(overlayManager, source: "menu_bar")
                } else if overlayManager.isOverlayEnabled {
                    appStore.toggleMascotOverlay(overlayManager, source: "menu_bar")
                }
            }
        )
    }

    private var shareUsageBinding: Binding<Bool> {
        Binding(
            get: { shareUsage },
            set: { share in
                AnalyticsService.shared.setEnabled(share)
                shareUsage = AnalyticsService.shared.isEnabled
            }
        )
    }

    private var muteBinding: Binding<Bool> {
        Binding(
            get: { sound.isMuted },
            set: { muted in
                sound.isMuted = muted
                AnalyticsService.shared.track(.soundMuteChanged, properties: ["muted": muted])
            }
        )
    }

    private var loginItemBinding: Binding<Bool> {
        Binding(
            get: { loginItem.isEnabled },
            set: { loginItem.setEnabled($0) }
        )
    }
}

/// What the menu bar's Show mascot shows. Pure.
enum MenuBarMascotState {
    static func isShown(enabled: Bool, snoozed: Bool) -> Bool {
        enabled && !snoozed
    }
}

/// "Connect agents": a checkmark per agent Masko can connect, the IDE
/// extensions that jump to the right terminal tab, and Repair connections.
private struct AgentConnectionsMenu: View {
    @Environment(AppStore.self) var appStore

    var body: some View {
        let connections = appStore.agentConnections
        Menu("Connect agents") {
            ForEach(AgentConnectionTarget.allCases) { target in
                let state = connections.state(target)
                Toggle(
                    AgentConnectionsMenuText.title(target, state: state),
                    isOn: Binding(
                        get: { state?.connected ?? false },
                        set: { _ in Task { await appStore.toggleAgentConnection(target) } }
                    )
                )
                // The same rule as the dial's Connect level: an agent that is not
                // installed cannot be connected, but a connected one can always
                // be disconnected.
                .disabled(state == nil || state?.status == .notInstalled || connections.working != nil)
            }

            let ides = appStore.ideExtensionStatusStore.statuses.filter(\.isDetected)
            if !ides.isEmpty {
                Divider()
                Section("Jump to the terminal tab in") {
                    ForEach(ides) { status in
                        Toggle(status.name, isOn: Binding(
                            get: { status.isInstalled },
                            set: { _ in Task { await appStore.toggleIDEExtension(status) } }
                        ))
                        .disabled(status.probeFailure != nil || appStore.ideExtensionStatusStore.isRefreshing)
                    }
                }
            }

            Divider()

            Button(appStore.isRepairingConnections ? "Repairing…" : "Repair connections") {
                Task { await appStore.repairConnections() }
            }
            .disabled(appStore.isRepairingConnections || !appStore.isReady)

            if let error = connections.lastError {
                Divider()
                Text(error)
            }
        }
    }
}

/// Row titles of "Connect agents". Pure.
enum AgentConnectionsMenuText {
    static func title(_ target: AgentConnectionTarget, state: AgentConnectionState?) -> String {
        if state?.status == .notInstalled {
            return "\(target.displayName) (not installed on this Mac)"
        }
        return target.displayName
    }
}
