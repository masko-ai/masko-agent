import AppKit
import Foundation

/// Uninstalls Masko Agent. First it removes what Masko Agent added outside
/// its own folders, with the installer that added each one: the agent hooks
/// (Claude Code and its other accounts, Codex, Cursor, Kimi Code, Grok
/// Build), the OpenCode and Hermes plugins and the IDE extension. Each
/// installer removes only Masko Agent's own entries, so nothing it did not
/// install is touched, Masko for Mac's hooks and plugins included. Then it
/// deletes Masko Agent's local data and settings. Every step runs on its
/// own: one failure never skips the others. The person moves
/// Masko Agent.app to the Trash at the end.
///
/// The IDE extension is the one piece both apps share (same extension id).
/// While Masko for Mac is installed it stays, because Masko for Mac uses it.
///
/// Performance: runs once, on demand. File edits and the IDE command line
/// tools run off the main thread (each IDE tool has a 20 s limit).
struct MaskoUninstaller {
    struct Step {
        /// Stable id, for logs and tests ("claude-code", "motion-helper").
        let id: String
        /// What the person reads when this step fails ("Hermes").
        let title: String
        let run: () async throws -> Void
    }

    var steps: [Step]
    var removeLocalData: () -> Void

    /// Runs every step, in order, whatever the others do. Returns the steps
    /// that failed.
    func removeIntegrations() async -> [Step] {
        var failed: [Step] = []
        for step in steps {
            do {
                try await step.run()
            } catch {
                print("[masko-agent] uninstall step \(step.id) failed: \(error)")
                failed.append(step)
            }
        }
        return failed
    }

    /// The real steps. Building them reads which Claude accounts exist; it
    /// removes nothing until `removeIntegrations` runs.
    @MainActor
    static func live() -> MaskoUninstaller {
        var steps: [Step] = [
            offMain("claude-code", "Claude Code") { try HookInstaller.uninstall(agent: HookInstaller.claude) },
        ]
        for (account, config) in HookInstaller.claudeExtraConfigs {
            steps.append(offMain("claude-code:\(account.id)", "Claude Code (\(account.label))") {
                try HookInstaller.uninstall(agent: config)
            })
        }
        steps += [
            offMain("codex", "Codex") { try HookInstaller.uninstall(agent: HookInstaller.codex) },
            offMain("cursor", "Cursor") { try HookInstaller.uninstall(agent: HookInstaller.cursor) },
            offMain("kimi-code", "Kimi Code") { try KimiHookInstaller.uninstall() },
            offMain("grok-build", "Grok Build") { try GrokHookInstaller.uninstall() },
            offMain("opencode", "OpenCode") { try OpenCodePluginInstaller.uninstall() },
            offMain("hermes", "Hermes") {
                // Only when Masko's plugin is there: never run Hermes for nothing.
                guard HermesPluginInstaller.status().hasPluginFootprint else { return }
                try HermesPluginInstaller.uninstall(removeTokenFile: true)
            },
            offMain("mascot-mcp", "the Masko MCP entries") {
                // Only our `masko-agent` entry, in each agent's MCP config.
                // Every agent is tried, so one failure is reported and the
                // rest still go.
                let registrar = MascotMCPRegistrar.live
                var firstError: Error?
                for target in AgentConnectionTarget.allCases {
                    do { try registrar.unregisterMascotMCP(for: target) } catch { firstError = firstError ?? error }
                }
                if let firstError { throw firstError }
            },
            offMain("ide-extension", "the IDE extension") {
                guard !isMaskoForMacInstalled() else { return }
                ExtensionInstaller.uninstall()
            },
        ]
        return MaskoUninstaller(steps: steps, removeLocalData: removeLocalDataFromThisMac)
    }

    private static func offMain(_ id: String, _ title: String, _ work: @escaping () throws -> Void) -> Step {
        Step(id: id, title: title) {
            try await Task.detached(priority: .userInitiated) { try work() }.value
        }
    }

    static func isMaskoForMacInstalled() -> Bool {
        NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: AppIdentity.maskoForMacBundleIdentifier
        ) != nil
    }

    /// The defaults domains this app writes: the pinned `UserDefaults.app`
    /// suite and the bundle's own (release or dev). Never Masko for Mac's
    /// `com.masko.desktop`, `masko` or `masko-code`.
    static var ownedDefaultsDomains: [String] {
        var domains = [AppIdentity.releaseBundleIdentifier, AppIdentity.developmentBundleIdentifier]
        if let bundleId = Bundle.main.bundleIdentifier, !domains.contains(bundleId) {
            domains.append(bundleId)
        }
        return domains
    }

    /// Masko Agent's own folders, caches, defaults and preference files.
    static func removeLocalDataFromThisMac() {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: AppIdentity.dataDirectory)
        try? fileManager.removeItem(at: LocalStorage.appSupportDir)
        try? fileManager.removeItem(at: VideoCache.shared.cacheDir.deletingLastPathComponent())
        for domain in ownedDefaultsDomains {
            UserDefaults.app.removePersistentDomain(forName: domain)
        }
        UserDefaults.app.synchronize()
        for domain in ownedDefaultsDomains {
            try? fileManager.removeItem(atPath: NSHomeDirectory() + "/Library/Preferences/\(domain).plist")
        }
    }

    /// The last click: data written since is deleted again, Finder shows
    /// Masko Agent.app so it can go to the Trash, and the app quits.
    @MainActor
    static func finishAndQuit() {
        removeLocalDataFromThisMac()
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NSApplication.shared.terminate(nil)
        }
    }
}
