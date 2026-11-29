import Foundation

enum SystemAppHealthProbes {
    static func codingAppProbes() -> [any AppHealthProbe] {
        [
            ClaudeCodeHealthProbe(),
            CodexHealthProbe(),
            KimiCodeHealthProbe(),
            GrokBuildHealthProbe(),
            OpenCodeHealthProbe(),
            CursorHealthProbe(),
            HermesHealthProbe(),
        ]
    }
}

struct OpenCodeHealthProbe: AppHealthProbe {
    let appId = "opencode"

    func snapshot(reason: AppHealthRefreshReason) async -> AppHealthSnapshot {
        let startedAt = Date()
        let result = await Task.detached(priority: .utility) {
            let installedVersion = ToolVersionProbe.detectOpenCode()
            let status = OpenCodePluginInstaller.status()
            return (installedVersion, status)
        }.value
        let overview: SystemAppOverviewStatus
        if !result.1.openCodeAvailable {
            overview = .unavailable
        } else {
            overview = result.1.registered ? .connected : .disconnected
        }
        return AppHealthProbeResult.make(
            appId: appId,
            reason: reason,
            startedAt: startedAt,
            status: overview,
            diagnostics: [
                "binary_detected": String(result.1.openCodeAvailable),
                "plugin_installed": String(result.1.pluginInstalled),
                "plugin_current": String(result.1.pluginCurrent),
                "token_current": String(result.1.tokenCurrent),
                "installed_version": result.0,
                "tested_version": OpenCodeCompatibility.testedVersion,
                "plugin_version": OpenCodePluginInstaller.pluginVersion,
                "version_review_required": String(
                    OpenCodeCompatibility.requiresReview(installedVersion: result.0)
                ),
            ]
        )
    }
}

struct GrokBuildHealthProbe: AppHealthProbe {
    let appId = "grok-build"

    func snapshot(reason: AppHealthRefreshReason) async -> AppHealthSnapshot {
        let startedAt = Date()
        let result = await Task.detached(priority: .utility) {
            let installedVersion = ToolVersionProbe.detectGrokBuild()
            return (
                installedVersion,
                installedVersion != "not-detected",
                GrokHookInstaller.isRegistered(),
                GrokHookInstaller.isLeaderEnabled()
            )
        }.value
        let status: SystemAppOverviewStatus
        if !result.1 {
            status = .unavailable
        } else {
            status = result.2 && result.3 ? .connected : .disconnected
        }
        return AppHealthProbeResult.make(
            appId: appId,
            reason: reason,
            startedAt: startedAt,
            status: status,
            diagnostics: [
                "binary_detected": String(result.1),
                "hook_registered": String(result.2),
                "shared_leader_enabled": String(result.3),
                "installed_version": result.0,
                "tested_version": GrokBuildCompatibility.testedVersion,
                "version_review_required": String(
                    GrokBuildCompatibility.requiresReview(installedVersion: result.0)
                ),
            ]
        )
    }
}

struct KimiCodeHealthProbe: AppHealthProbe {
    let appId = "kimi-code"

    func snapshot(reason: AppHealthRefreshReason) async -> AppHealthSnapshot {
        let startedAt = Date()
        let result = await Task.detached(priority: .utility) {
            let installedVersion = ToolVersionProbe.detectKimiCode()
            return (
                installedVersion,
                installedVersion != "not-detected",
                KimiHookInstaller.isRegistered()
            )
        }.value
        let status: SystemAppOverviewStatus
        if !result.1 {
            status = .unavailable
        } else {
            status = result.2 ? .connected : .disconnected
        }
        return AppHealthProbeResult.make(
            appId: appId,
            reason: reason,
            startedAt: startedAt,
            status: status,
            diagnostics: [
                "binary_detected": String(result.1),
                "hook_registered": String(result.2),
                "installed_version": result.0,
                "tested_version": KimiCodeCompatibility.testedVersion,
                "version_review_required": String(
                    KimiCodeCompatibility.requiresReview(installedVersion: result.0)
                ),
            ]
        )
    }
}

struct ClaudeCodeHealthProbe: AppHealthProbe {
    let appId = "claude-code"

    func snapshot(reason: AppHealthRefreshReason) async -> AppHealthSnapshot {
        let startedAt = Date()
        // Aggregate across the default account and every extra
        // CLAUDE_CONFIG_DIR account: a broken extra should surface here,
        // not only in its settings row.
        let (defaultRegistered, missingExtras, installedVersion) = await Task.detached(priority: .utility) {
            (
                HookInstaller.isRegistered(),
                HookInstaller.claudeExtraConfigs
                    .filter { !HookInstaller.isRegistered(agent: $0.config) }
                    .map(\.account.label),
                ToolVersionProbe.detectClaudeCode()
            )
        }.value
        let fullyRegistered = defaultRegistered && missingExtras.isEmpty
        var diagnostics = [
            "hook_registered": String(defaultRegistered),
            "installed_version": installedVersion,
            "tested_version": AgentIntegrationCompatibility.claudeCodeTestedVersion,
            "version_review_required": String(AgentIntegrationCompatibility.requiresReview(
                installedVersion: installedVersion,
                testedVersion: AgentIntegrationCompatibility.claudeCodeTestedVersion
            )),
        ]
        if !missingExtras.isEmpty {
            diagnostics["accounts_missing_hooks"] = missingExtras.joined(separator: ", ")
        }
        return AppHealthProbeResult.make(
            appId: appId,
            reason: reason,
            startedAt: startedAt,
            status: fullyRegistered ? .connected : .disconnected,
            diagnostics: diagnostics
        )
    }
}

struct CodexHealthProbe: AppHealthProbe {
    let appId = "codex"

    func snapshot(reason: AppHealthRefreshReason) async -> AppHealthSnapshot {
        let startedAt = Date()
        let result = await Task.detached(priority: .utility) {
            let registered = HookInstaller.isCodexRegistered()
            let binaryDetected = LocalBinaryResolver.resolve(
                "codex",
                explicitPaths: ["/usr/local/bin/codex", "/opt/homebrew/bin/codex"]
            ) != nil
            let sessionLogsDetected = FileManager.default.fileExists(
                atPath: CodexSessionMonitor.defaultSessionsRoot.path
            )
            let installedVersion = ToolVersionProbe.detectCodexCLI()
            return (registered, binaryDetected, sessionLogsDetected, installedVersion)
        }.value
        let connected = result.0 || result.1 || result.2
        return AppHealthProbeResult.make(
            appId: appId,
            reason: reason,
            startedAt: startedAt,
            status: connected ? .connected : .disconnected,
            diagnostics: [
                "binary_detected": String(result.1),
                "hook_registered": String(result.0),
                "session_logs_detected": String(result.2),
                "installed_version": result.3,
                "tested_version": AgentIntegrationCompatibility.codexTestedVersion,
                "version_review_required": String(AgentIntegrationCompatibility.requiresReview(
                    installedVersion: result.3,
                    testedVersion: AgentIntegrationCompatibility.codexTestedVersion
                )),
            ]
        )
    }
}

struct CursorHealthProbe: AppHealthProbe {
    let appId = "cursor"

    func snapshot(reason: AppHealthRefreshReason) async -> AppHealthSnapshot {
        let startedAt = Date()
        let result = await Task.detached(priority: .utility) {
            let desktopDetected = ToolVersionProbe.detectCursorDesktop() != "not-installed"
            let installedVersion = ToolVersionProbe.detectCursorCLI()
            let cliDetected = installedVersion != "not-detected"
            let registered = HookInstaller.isCursorRegistered()
            return (desktopDetected, cliDetected, registered, installedVersion)
        }.value
        let available = result.0 || result.1
        let status: SystemAppOverviewStatus
        if !available {
            status = .unavailable
        } else {
            status = result.2 ? .connected : .disconnected
        }
        return AppHealthProbeResult.make(
            appId: appId,
            reason: reason,
            startedAt: startedAt,
            status: status,
            diagnostics: [
                "cli_detected": String(result.1),
                "desktop_detected": String(result.0),
                "hook_registered": String(result.2),
                "installed_version": result.3,
                "tested_version": AgentIntegrationCompatibility.cursorTestedVersion,
                "version_review_required": String(AgentIntegrationCompatibility.requiresReview(
                    installedVersion: result.3,
                    testedVersion: AgentIntegrationCompatibility.cursorTestedVersion
                )),
            ]
        )
    }
}

struct HermesHealthProbe: AppHealthProbe {
    let appId = "hermes"

    func snapshot(reason: AppHealthRefreshReason) async -> AppHealthSnapshot {
        let startedAt = Date()
        let result = await Task.detached(priority: .utility) {
            let installedVersion = ToolVersionProbe.detectHermes()
            let binaryDetected = installedVersion != "not-detected"
            let pluginFilesInstalled = HermesPluginInstaller.isInstalled()
            let pluginCurrent = HermesPluginInstaller.isPluginCurrent()
            let pluginEnabled = HermesPluginInstaller.isEnabled()
            let tokenCurrent = HermesPluginInstaller.isTokenWritten()
            return (
                binaryDetected,
                pluginFilesInstalled,
                pluginCurrent,
                pluginEnabled,
                tokenCurrent,
                installedVersion
            )
        }.value

        let status: SystemAppOverviewStatus
        let latestHookSeen: Bool
        if !result.0 {
            status = .unavailable
            latestHookSeen = false
        } else if !(result.1 && result.2 && result.3 && result.4) {
            status = .disconnected
            latestHookSeen = false
        } else {
            let latestEvent = await MainActor.run {
                HookDiagnostics.shared.latestRealHook { entry in
                    let haystack = ((entry.assistantClientKind ?? "") + " " + (entry.source ?? "")).lowercased()
                    return haystack.contains("hermes")
                }
            }
            latestHookSeen = latestEvent != nil
            status = latestHookSeen ? .connected : .ready
        }

        return AppHealthProbeResult.make(
            appId: appId,
            reason: reason,
            startedAt: startedAt,
            status: status,
            diagnostics: [
                "binary_detected": String(result.0),
                "latest_hook_seen": String(latestHookSeen),
                "plugin_current": String(result.2),
                "plugin_enabled": String(result.3),
                "plugin_files_installed": String(result.1),
                "token_current": String(result.4),
                "installed_version": result.5,
                "tested_version": AgentIntegrationCompatibility.hermesTestedVersion,
                "version_review_required": String(AgentIntegrationCompatibility.requiresReview(
                    installedVersion: result.5,
                    testedVersion: AgentIntegrationCompatibility.hermesTestedVersion
                )),
            ]
        )
    }
}
