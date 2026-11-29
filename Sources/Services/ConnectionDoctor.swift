import Foundation

@MainActor
protocol ConnectionDoctorNotificationReading {
    func totalCount() -> Int
    func latest() -> NotificationMessage?
}

extension NotificationStore: ConnectionDoctorNotificationReading {}

@MainActor
protocol ConnectionDoctorSessionReading {
    var activeSessionCount: Int { get }
}

extension ControlSessionSurface: ConnectionDoctorSessionReading {}

@MainActor
protocol ConnectionDoctorMascotReading {
    var mascots: [SavedMascot] { get }
}

extension MascotStore: ConnectionDoctorMascotReading {}

/// Diagnoses and repairs the connection between Masko and local agent tools.
///
/// Responsibility split:
/// - Each installer owns its install-state checks (binary present, binary
///   up to date, hooks or plugin registered in the agent's config).
/// - `ConnectionDoctor` decides which integrations are in scope, owns runtime
///   checks (server health, port consistency, agent process, end-to-end
///   delivery, last event) and orchestrates repair.
///
/// Scope is the user's choice: an integration the user disconnected from the
/// menu bar is reported as disconnected, not as a fault, and repair never
/// writes config for it or reconnects it.
///
/// AppStore builds one per repair or report, so nothing observes it: the menu
/// reads `AppStore.isRepairingConnections` instead.
@MainActor
final class ConnectionDoctor {

    typealias Check = HookInstaller.Check
    private static let doctorPingEventName = "MaskoDoctorPing"

    /// Every integration, in display order. Which ones are connected is
    /// `isDisconnected`, read per integration.
    static var activeIntegrations: [AgentConnectionTarget] {
        AgentConnectionTarget.allCases
    }

    private(set) var checks: [Check] = []
    /// One line per integration whose repair failed, shown in the doctor.
    private(set) var repairError: String?

    private let localServer: LocalServer
    private let notifications: any ConnectionDoctorNotificationReading
    private let sessions: any ConnectionDoctorSessionReading
    private let mascotStore: any ConnectionDoctorMascotReading

    init(
        localServer: LocalServer,
        notifications: any ConnectionDoctorNotificationReading,
        sessions: any ConnectionDoctorSessionReading,
        mascotStore: any ConnectionDoctorMascotReading
    ) {
        self.localServer = localServer
        self.notifications = notifications
        self.sessions = sessions
        self.mascotStore = mascotStore
    }

    // MARK: - Diagnostics

    func runDiagnostics() async {
        checks = []
        let integrations = Self.activeIntegrations
        let connected = Self.intendedIntegrations()

        // Install-state checks, owned by each installer.
        checks.append(contentsOf: HookInstaller.verifyBinary())
        checks.append(HTTPTokenFile.verify())
        checks.append(Self.checkMCPBridge())
        for integration in integrations {
            checks.append(contentsOf: connected.contains(integration)
                ? Self.installChecks(for: integration)
                : [Self.notConnectedCheck(integration)])
        }

        // Runtime checks
        checks.append(checkServerRunning())
        checks.append(checkPortFile())
        checks.append(await checkHealthEndpoint())
        checks.append(checkAgentProcess())
        for integration in connected {
            if let check = await checkHookDelivery(for: integration) {
                checks.append(check)
            }
        }
        for integration in connected {
            if let check = checkActivity(for: integration) {
                checks.append(check)
            }
        }
        checks.append(checkLastEvent())
    }

    /// The stdio bridge every agent's `masko-agent` MCP entry runs.
    nonisolated static func checkMCPBridge(path: String = MascotMCPRegistrar.defaultBridgePath) -> Check {
        let installed = FileManager.default.isExecutableFile(atPath: path)
        return Check(
            id: "mcp_bridge",
            name: "Masko MCP bridge",
            status: installed ? .ok : .warning,
            message: installed
                ? "Installed at \(path)"
                : "Not installed at \(path); it is installed at the next launch of Masko Agent.",
            canAutoFix: false
        )
    }

    /// The checks of the last `runDiagnostics()` as plain text, one line
    /// each, problems first: what the local MCP's `get_diagnostics` returns
    /// to an agent. Pure over `checks`.
    nonisolated static func textReport(_ checks: [Check]) -> String {
        guard !checks.isEmpty else { return "No checks ran." }
        let rank: [Check.Status: Int] = [.error: 0, .warning: 1, .ok: 2]
        let ordered = checks.enumerated().sorted { lhs, rhs in
            let left = rank[lhs.element.status] ?? 3
            let right = rank[rhs.element.status] ?? 3
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map(\.element)
        let errors = checks.filter { $0.status == .error }.count
        let warnings = checks.filter { $0.status == .warning }.count
        var lines = ["\(errors) error(s), \(warnings) warning(s), \(checks.count - errors - warnings) ok."]
        for check in ordered {
            let fix = check.status != .ok && check.canAutoFix ? " (Repair connections fixes this)" : ""
            lines.append("[\(check.status.rawValue)] \(check.name): \(check.message)\(fix)")
        }
        return lines.joined(separator: "\n")
    }

    private static func installChecks(for integration: AgentConnectionTarget) -> [Check] {
        switch integration {
        case .claudeCode: return HookInstaller.verifyClaude()
        case .codex: return [HookInstaller.checkHooksRegistered(agent: HookInstaller.codex)]
        case .cursor: return [HookInstaller.checkHooksRegistered(agent: HookInstaller.cursor)]
        case .kimiCode: return [KimiHookInstaller.verify()]
        case .grokBuild: return [GrokHookInstaller.verify()]
        case .hermes: return HermesPluginInstaller.verify()
        case .openCode: return OpenCodePluginInstaller.verify()
        }
    }

    /// Connecting is opt-in in Masko Agent: only Claude Code is connected
    /// at launch (unless the person disconnected it), the others only once
    /// the person connects them from the dial, the menu bar or the local
    /// MCP. So the doctor checks, and Repair fixes, only these. Before, it
    /// checked every agent not explicitly disconnected, the Masko for Mac
    /// rule, so an agent never connected read as a broken connection and
    /// Repair connected it without asking. Pure.
    nonisolated static func connectionIntended(
        _ integration: AgentConnectionTarget,
        connected: Bool,
        explicitlyDisconnected: Bool
    ) -> Bool {
        if explicitlyDisconnected { return false }
        return integration == .claudeCode || connected
    }

    private static func intendedIntegrations() -> [AgentConnectionTarget] {
        activeIntegrations.filter { integration in
            connectionIntended(
                integration,
                connected: AgentConnectionInstallers.live.read(integration).connected,
                explicitlyDisconnected: integration.isDisconnected
            )
        }
    }

    /// Not a problem: the agent is simply not connected.
    nonisolated static func notConnectedCheck(_ integration: AgentConnectionTarget) -> Check {
        Check(
            id: "not_connected_\(integration.rawValue)",
            name: integration.displayName,
            status: .ok,
            message: "Not connected. Connect it from the mascot's dial, the menu bar or connect_agent to get reactions.",
            canAutoFix: false
        )
    }

    // MARK: - Runtime checks

    private func checkServerRunning() -> Check {
        if localServer.isRunning {
            return Check(
                id: "server_running",
                name: "Masko is listening",
                status: .ok,
                message: "Ready for your agents (port \(localServer.port))",
                canAutoFix: true
            )
        }
        return Check(
            id: "server_running",
            name: "Masko is listening",
            status: .error,
            message: "Not listening. Repair starts it again.",
            canAutoFix: true
        )
    }

    /// Compares `~/.masko-agent/port` (what hook-sender reads at exec time)
    /// against the running server's port. A mismatch means hook-sender will
    /// POST to the wrong port and events will never arrive.
    private func checkPortFile() -> Check {
        let serverPort = localServer.port
        guard let filePort = LocalServer.runtimePortFileValue() else {
            return Check(
                id: "port_match",
                name: "Agents can find Masko",
                status: .error,
                message: "Agents do not know where to reach Masko (port \(serverPort)). Repair fixes it.",
                canAutoFix: true
            )
        }
        guard localServer.isRunning else {
            return Check(
                id: "port_match",
                name: "Agents can find Masko",
                status: .warning,
                message: "Agents look for Masko on port \(filePort), but Masko is not listening",
                canAutoFix: true
            )
        }
        if filePort == serverPort {
            return Check(
                id: "port_match",
                name: "Agents can find Masko",
                status: .ok,
                message: "Agents and Masko agree on port \(serverPort)",
                canAutoFix: true
            )
        }
        return Check(
            id: "port_match",
            name: "Agents can find Masko",
            status: .error,
            message: "Agents look on port \(filePort), Masko is on \(serverPort). Repair fixes it.",
            canAutoFix: true
        )
    }

    private func checkHealthEndpoint() async -> Check {
        let port = localServer.port
        let url = URL(string: "http://localhost:\(port)/health")!
        var request = URLRequest(url: url)
        request.timeoutInterval = 2

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                return Check(
                    id: "health_check",
                    name: "Masko answers",
                    status: .ok,
                    message: "Answers on port \(port)",
                    canAutoFix: false
                )
            }
            return Check(
                id: "health_check",
                name: "Masko answers",
                status: .error,
                message: "Answered with an error",
                canAutoFix: false
            )
        } catch {
            return Check(
                id: "health_check",
                name: "Masko answers",
                status: .error,
                message: "No answer on port \(port)",
                canAutoFix: false
            )
        }
    }

    private func checkAgentProcess() -> Check {
        var found: [String] = []
        // Only these five, matched by exact process name: widening the list
        // to every agent's process matchers would change the doctor message.
        let agents: [(process: String, target: AgentConnectionTarget)] = [
            ("claude", .claudeCode),
            ("codex", .codex),
            ("kimi", .kimiCode),
            ("opencode", .openCode),
            ("hermes", .hermes),
        ]
        for agent in agents {
            if AgentProcessDetector.isRunning(
                source: agent.target.source,
                matchers: [["-x", agent.process]]
            ) {
                found.append(agent.target.displayName)
            }
        }

        if !found.isEmpty {
            return Check(
                id: "claude_process",
                name: "Agents running now",
                status: .ok,
                message: "Running: \(found.joined(separator: ", "))",
                canAutoFix: false
            )
        }
        return Check(
            id: "claude_process",
            name: "Agents running now",
            status: .warning,
            message: "No Claude Code, Codex, Kimi Code, OpenCode or Hermes running right now",
            canAutoFix: false
        )
    }

    /// Hermes and OpenCode talk to the local API directly, not through
    /// hook-sender, so they have no delivery test.
    private func checkHookDelivery(for integration: AgentConnectionTarget) async -> Check? {
        switch integration {
        case .claudeCode:
            return await checkHookDelivery(agent: HookInstaller.claude)
        case .codex:
            return await checkHookDelivery(agent: HookInstaller.codex)
        case .cursor:
            return await checkHookDelivery(agent: HookInstaller.cursor)
        case .kimiCode:
            return await checkHookDelivery(
                id: "kimi-code",
                displayName: "Kimi Code",
                extraArgs: ["--source", "kimi-code"]
            )
        case .grokBuild:
            return await checkHookDelivery(
                id: "grok-build",
                displayName: "Grok Build",
                extraArgs: ["--source", "grok-build"]
            )
        case .hermes, .openCode:
            return nil
        }
    }

    private func checkActivity(for integration: AgentConnectionTarget) -> Check? {
        switch integration {
        case .claudeCode: return hookActivityCheck(agent: HookInstaller.claude)
        case .codex: return hookActivityCheck(agent: HookInstaller.codex)
        case .cursor: return hookActivityCheck(agent: HookInstaller.cursor)
        case .hermes:
            return activityCheck(
                id: "hermes",
                name: "Hermes",
                emptyMessage: "No recent Hermes events seen. Open Hermes and send a message after installing the plugin."
            ) { AppStore.diagnosticEntry($0, matches: .hermes) }
        case .openCode:
            return activityCheck(
                id: "opencode",
                name: "OpenCode",
                emptyMessage: "No recent OpenCode events seen. Start a normal session after installing the plugin."
            ) { AppStore.diagnosticEntry($0, matches: .openCode) }
        case .kimiCode, .grokBuild: return nil
        }
    }

    private func hookActivityCheck(agent: HookInstaller.AgentConfig) -> Check {
        activityCheck(
            id: agent.id,
            name: agent.displayName,
            emptyMessage: "Nothing heard from \(agent.displayName) lately. Use it once, then run this again.",
            unnamedEvent: "unknown"
        ) { Self.matchesAgent($0, agent: agent) }
    }

    /// Pipes a test event through the hook-sender binary for one agent path.
    /// End-to-end proof that binary -> port file -> server -> router works.
    private func checkHookDelivery(agent: HookInstaller.AgentConfig) async -> Check {
        await checkHookDelivery(
            id: agent.id,
            displayName: agent.displayName,
            extraArgs: agent.extraArgs
        )
    }

    private func checkHookDelivery(
        id: String,
        displayName: String,
        extraArgs: [String]
    ) async -> Check {
        let checkId = "hook_delivery_\(id)"
        let checkName = "\(displayName) test message"
        let binaryPath = HookInstaller.binaryPath
        guard FileManager.default.isExecutableFile(atPath: binaryPath) else {
            return Check(
                id: checkId,
                name: checkName,
                status: .error,
                message: "Masko's agent link cannot run, so this was not tested. Repair fixes it.",
                canAutoFix: true
            )
        }

        guard localServer.isRunning else {
            return Check(
                id: checkId,
                name: checkName,
                status: .error,
                message: "Masko is not listening, so this was not tested. Repair fixes it.",
                canAutoFix: true
            )
        }

        let testId = UUID().uuidString

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = extraArgs

        let inputPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = inputPipe
        process.standardOutput = Pipe()
        process.standardError = stderrPipe

        let testSessionId = "doctor-test-\(testId)"
        let hookEventName = Self.doctorPingEventName
        let testPayload = """
        {"hook_event_name":"\(hookEventName)","message":"masko-doctor-test-\(testId)","session_id":"\(testSessionId)"}
        """

        do {
            try process.run()
            inputPipe.fileHandleForWriting.write(testPayload.data(using: .utf8)!)
            inputPipe.fileHandleForWriting.closeFile()
            process.waitUntilExit()
        } catch {
            return Check(
                id: checkId,
                name: checkName,
                status: .error,
                message: "The test could not start: \(error.localizedDescription)",
                canAutoFix: true
            )
        }

        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrStr = String(data: stderrData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if process.terminationStatus != 0 {
            return Check(
                id: checkId,
                name: checkName,
                status: .error,
                message: "The test stopped with an error (code \(process.terminationStatus))\(stderrStr.isEmpty ? "" : ": \(stderrStr)")",
                canAutoFix: true
            )
        }

        // Give the server a beat to process the POST.
        try? await Task.sleep(nanoseconds: 1_000_000_000)

        let routed = HookDiagnostics.shared.hasRoutedHook(
            sessionId: testSessionId,
            hookEventName: hookEventName
        )

        if routed {
            return Check(
                id: checkId,
                name: checkName,
                status: .ok,
                message: "A test message reached Masko",
                canAutoFix: false
            )
        }

        let decoded = HookDiagnostics.shared.hasDecodedHook(
            sessionId: testSessionId,
            hookEventName: hookEventName
        )
        if decoded {
            return Check(
                id: checkId,
                name: checkName,
                status: .warning,
                message: "A test message reached Masko, but nothing picked it up",
                canAutoFix: false
            )
        }

        return Check(
            id: checkId,
            name: checkName,
            status: .error,
            message: "The test message did not reach Masko\(stderrStr.isEmpty ? "" : " (\(stderrStr))")",
            canAutoFix: false
        )
    }

    /// Checks whether real agent events, not Doctor synthetic test events,
    /// have reached the local server recently. This complements hook delivery:
    /// delivery proves Masko can receive a test hook; real activity proves
    /// the agent is actually invoking hook-sender during normal sessions.
    private func activityCheck(
        id: String,
        name: String,
        emptyMessage: String,
        unnamedEvent: String = "event",
        matching matches: (HookDiagnostics.Entry) -> Bool
    ) -> Check {
        let count = HookDiagnostics.shared.realHookCount(matching: matches)
        guard let latest = HookDiagnostics.shared.latestRealHook(matching: matches) else {
            return Check(
                id: "real_hook_activity_\(id)",
                name: "\(name) activity",
                status: .warning,
                message: emptyMessage,
                canAutoFix: false
            )
        }

        let age = Date().timeIntervalSince(latest.receivedAt)
        return Check(
            id: "real_hook_activity_\(id)",
            name: "\(name) activity",
            status: age < 300 ? .ok : .warning,
            message: "Last heard \(Self.formatAge(age)), \(latest.hookEventName ?? unnamedEvent) (\(count) recent events)",
            canAutoFix: false
        )
    }

    private func checkLastEvent() -> Check {
        let total = notifications.totalCount()
        guard let last = notifications.latest() else {
            return Check(
                id: "last_event",
                name: "Last notice shown",
                status: .warning,
                message: "No notice shown yet",
                canAutoFix: false
            )
        }

        let age = Date().timeIntervalSince(last.createdAt)
        let ageStr = Self.formatAge(age)

        let status: Check.Status = age < 300 ? .ok : (age < 3600 ? .warning : .error)

        return Check(
            id: "last_event",
            name: "Last notice shown",
            status: status,
            message: "\(last.category.rawValue), \(ageStr) (\(total) in all)",
            canAutoFix: false
        )
    }

    // MARK: - Repair

    func repairAll() async {
        repairError = nil

        // 1. Restart server if not running.
        if !localServer.isRunning {
            localServer.restart(port: localServer.port)
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        localServer.ensureRuntimePortFile()

        // 2. Refresh the hook binary, then each connected integration on its
        //    own so one failure never skips the others.
        var failures: [String] = []
        do {
            try HookInstaller.ensureBinaryExists()
        } catch {
            failures.append("Agent link: \(error.localizedDescription)")
        }
        do {
            try HTTPTokenFile.writeCurrent()
        } catch {
            failures.append("Agent key: \(error.localizedDescription)")
        }
        for integration in Self.intendedIntegrations() {
            do {
                try Self.repair(integration)
            } catch {
                failures.append("\(integration.displayName): \(error.localizedDescription)")
            }
        }
        repairError = failures.isEmpty ? nil : failures.joined(separator: "\n")

        // 3. Re-run diagnostics to verify.
        await runDiagnostics()
    }

    private static func repair(_ integration: AgentConnectionTarget) throws {
        switch integration {
        case .claudeCode:
            try HookInstaller.install()
            for (_, config) in HookInstaller.claudeExtraConfigs {
                try HookInstaller.install(agent: config)
            }
        case .codex:
            try HookInstaller.installCodex()
        case .cursor:
            try HookInstaller.installCursor()
        case .kimiCode:
            try KimiHookInstaller.install()
        case .grokBuild:
            try GrokHookInstaller.install()
        case .hermes:
            guard HermesPluginInstaller.status().canRepairExistingInstall else { return }
            try HermesPluginInstaller.install()
        case .openCode:
            guard OpenCodePluginInstaller.isOpenCodeAvailable() else { return }
            try OpenCodePluginInstaller.install()
        }
    }

    // MARK: - Report Payload

    /// `launchInstallError` surfaces any error from
    /// `HookInstaller.syncLaunchHooks()` at app start. Stored on AppStore;
    /// passed in here so ConnectionDoctor stays decoupled from it.
    ///
    /// The report leaves this Mac, so it carries only Masko's own hooks and
    /// log lines, and every string has the home folder replaced by `~`.
    func buildReportPayload(launchInstallError: String? = nil) -> [String: Any] {
        Self.redactedForReport(unredactedReportPayload(launchInstallError: launchInstallError)) as? [String: Any] ?? [:]
    }

    private func unredactedReportPayload(launchInstallError: String?) -> [String: Any] {
        var checkPayloads: [[String: Any]] = []
        for check in checks {
            checkPayloads.append([
                "name": check.id,
                "status": check.status.rawValue,
                "message": check.message,
            ])
        }

        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString

        let lastEventAge: Int?
        if let last = notifications.latest() {
            lastEventAge = Int(Date().timeIntervalSince(last.createdAt))
        } else {
            lastEventAge = nil
        }

        let settingsLocalExists = FileManager.default.fileExists(
            atPath: NSHomeDirectory() + "/.claude/settings.local.json"
        )

        let settingsHash: String
        if let settingsData = try? Data(contentsOf: URL(fileURLWithPath: HookInstaller.claudeSettingsPath)) {
            settingsHash = "\(settingsData.count) bytes"
        } else {
            settingsHash = "missing"
        }

        let otherHooks = Self.detectOtherHookManagers()

        return [
            "app_version": "\(appVersion) (\(buildNumber))",
            "os_version": osVersion,
            "checks": checkPayloads,
            "active_integrations": Self.activeIntegrations.map(\.rawValue),
            "active_sessions": sessions.activeSessionCount,
            "total_events": notifications.totalCount(),
            "last_event_age_seconds": lastEventAge as Any,
            "settings_local_exists": settingsLocalExists,
            "settings_json_size": settingsHash,
            "other_hook_managers": otherHooks,
            "claude_hook_logs": Self.getRecentClaudeHookLogs(),
            "hook_sender_log_tail": Self.getRecentHookSenderLogs(),
            "recent_hook_diagnostics": HookDiagnostics.shared.recentPayload(),
            "hooks_config": Self.getHooksConfig(),
            "mascots": mascotPayloads(),
            "repair_error": repairError as Any,
            "launch_install_error": launchInstallError as Any,
        ]
    }

    private func mascotPayloads() -> [[String: Any]] {
        mascotStore.mascots.map { mascot in
            [
                "id": mascot.id.uuidString,
                "name": mascot.name,
                "template_slug": mascot.templateSlug ?? NSNull(),
                "listing_id": mascot.listingId ?? NSNull(),
                "mascot_version": mascot.mascotVersion ?? NSNull(),
                "marketplace_release_content_hash": mascot.marketplaceReleaseContentHash ?? NSNull(),
                "preview_video_url": mascot.previewVideoUrl ?? NSNull(),
                "public_canvas_id": mascot.publicCanvasId ?? NSNull(),
                "public_release_id": mascot.publicReleaseId ?? NSNull(),
                "public_release_number": mascot.publicReleaseNumber ?? NSNull(),
                "added_at": Self.reportDateFormatter.string(from: mascot.addedAt),
                "graph": Self.jsonObject(mascot.config) ?? NSNull(),
            ]
        }
    }

    private static func jsonObject<T: Encodable>(_ value: T) -> Any? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static let reportDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// Send diagnostic report to masko.ai and return the short code.
    func sendReport(launchInstallError: String? = nil) async -> String? {
        let payload = buildReportPayload(launchInstallError: launchInstallError)

        let urlString = Constants.maskoBaseURL + "/api/debug-reports"
        guard let url = URL(string: urlString) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10

        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        request.httpBody = body

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let shortCode = json["short_code"] as? String {
                return shortCode
            }
            return nil
        } catch {
            print("[ConnectionDoctor] Failed to send report: \(error)")
            return nil
        }
    }

    /// Detect non-masko hook commands in settings.json.
    static func detectOtherHookManagers() -> [String] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: HookInstaller.claudeSettingsPath)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any] else { return [] }

        var others: Set<String> = []
        for (_, value) in hooks {
            guard let entries = value as? [[String: Any]] else { continue }
            for entry in entries {
                guard let innerHooks = entry["hooks"] as? [[String: Any]] else { continue }
                for hook in innerHooks {
                    // Masko for Mac's hook counts as another manager here.
                    if let command = hook["command"] as? String,
                       !HookInstaller.isCurrentCommand(command) {
                        others.insert(hookProgramName(command))
                    }
                }
            }
        }
        return Array(others).sorted()
    }

    /// The program a hook command runs, by file name only ("node", "lint.sh"),
    /// never its arguments, which can hold URLs or keys. Anything that does
    /// not look like a plain program name is reported as "other".
    nonisolated static func hookProgramName(_ command: String) -> String {
        let program = command.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let name = (program as NSString).lastPathComponent
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard !name.isEmpty, name.count <= 40,
              name.unicodeScalars.allSatisfy(allowed.contains) else { return "other" }
        return name
    }

    /// Masko's own entries of the "hooks" section of ~/.claude/settings.json.
    /// Other tools' hooks stay on this Mac: only their names go in the
    /// report, through `other_hook_managers`.
    static func getHooksConfig() -> Any {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: HookInstaller.claudeSettingsPath)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] else { return "missing" }
        return maskoHooksOnly(hooks)
    }

    /// Keeps, per hook event, only the matcher groups and hooks whose
    /// command mentions Masko.
    static func maskoHooksOnly(_ hooks: Any) -> [String: Any] {
        guard let byEvent = hooks as? [String: Any] else { return [:] }
        var kept: [String: Any] = [:]
        for (event, value) in byEvent {
            guard let groups = value as? [[String: Any]] else { continue }
            let maskoGroups = groups.compactMap { group -> [String: Any]? in
                let inner = (group["hooks"] as? [[String: Any]] ?? []).filter { hook in
                    (hook["command"] as? String)?.localizedCaseInsensitiveContains("masko") == true
                }
                guard !inner.isEmpty else { return nil }
                var copy = group
                copy["hooks"] = inner
                return copy
            }
            if !maskoGroups.isEmpty { kept[event] = maskoGroups }
        }
        return kept
    }

    /// Replaces the home folder with `~` in every string of a JSON-like
    /// value, including other users' `/Users/<name>` paths.
    static func redactedForReport(_ value: Any) -> Any {
        switch value {
        case let string as String:
            return redactPaths(string)
        case let dict as [String: Any]:
            return dict.mapValues { redactedForReport($0) }
        case let array as [Any]:
            return array.map { redactedForReport($0) }
        default:
            return value
        }
    }

    static func redactPaths(_ text: String, home: String = NSHomeDirectory()) -> String {
        var redacted = text.replacingOccurrences(of: home, with: "~")
        redacted = redacted.replacingOccurrences(
            of: "/Users/[^/\\s\"']+",
            with: "/Users/~",
            options: .regularExpression
        )
        return redacted
    }

    /// Last hook-sender status lines. The hook-sender log records event names,
    /// source tags, ports, byte counts, and HTTP status, but not hook payloads.
    static func getRecentHookSenderLogs(limit: Int = 100) -> [String] {
        let logPath = NSHomeDirectory() + "/.masko-agent/hook-sender.log"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: logPath)),
              let content = String(data: data, encoding: .utf8) else { return [] }

        let lines = content.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Array(lines.suffix(limit))
    }

    /// Last 50 lines about Masko's hook (mentioning "masko" or "hook-sender")
    /// from the most recent Claude Code debug log. Other lines can hold
    /// commands and tool inputs, so they stay on this Mac.
    static func getRecentClaudeHookLogs() -> [String] {
        let debugDir = NSHomeDirectory() + "/.claude/debug"
        let latestLink = debugDir + "/latest"
        let fm = FileManager.default

        let logPath: String
        if let resolved = try? fm.destinationOfSymbolicLink(atPath: latestLink) {
            logPath = resolved.hasPrefix("/") ? resolved : debugDir + "/" + resolved
        } else {
            guard let files = try? fm.contentsOfDirectory(atPath: debugDir) else { return [] }
            let sorted = files
                .filter { $0.hasSuffix(".txt") }
                .compactMap { name -> (String, Date)? in
                    let path = debugDir + "/" + name
                    guard let attrs = try? fm.attributesOfItem(atPath: path),
                          let date = attrs[.modificationDate] as? Date else { return nil }
                    return (path, date)
                }
                .sorted { $0.1 > $1.1 }
            guard let newest = sorted.first else { return [] }
            logPath = newest.0
        }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: logPath)),
              let content = String(data: data, encoding: .utf8) else { return [] }

        let lines = content.components(separatedBy: "\n")
        let hookLines = lines.filter {
            $0.localizedCaseInsensitiveContains("masko") || $0.localizedCaseInsensitiveContains("hook-sender")
        }
        return Array(hookLines.suffix(50))
    }

    private static func matchesAgent(_ entry: HookDiagnostics.Entry, agent: HookInstaller.AgentConfig) -> Bool {
        let kind = entry.assistantClientKind
        let source = entry.source
        switch agent.id {
        case HookInstaller.claude.id:
            return kind == "claude" || source == "claude" || source == "claude-code"
        case HookInstaller.codex.id:
            return kind == "codexCLI" ||
                kind == "codexDesktop" ||
                kind == "codex" ||
                source == "codex-cli" ||
                source == "codex" ||
                source == "cli"
        case HookInstaller.cursor.id:
            return kind == "cursor" || source == "cursor" || source?.hasPrefix("cursor-") == true
        default:
            return false
        }
    }

    private static func formatAge(_ age: TimeInterval) -> String {
        if age < 60 {
            return "\(Int(age))s ago"
        }
        if age < 3600 {
            return "\(Int(age / 60))m ago"
        }
        return "\(Int(age / 3600))h ago"
    }
}
