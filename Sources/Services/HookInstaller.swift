import Foundation

/// Manages hook registration for every AI coding assistant we ingest from.
///
/// Claude Code and Codex use nested command hooks
/// (`{"hooks": {"<EventName>": [{"matcher": "", "hooks": [{"type": "command", "command": "..."}]}]}}`).
/// Cursor uses direct command hooks
/// (`{"version": 1, "hooks": {"<eventName>": [{"type": "command", "command": "..."}]}}`).
///
/// Single source of truth for:
/// - On-disk paths (binary, settings.json, hooks.json)
/// - The list of events we hook per agent
/// - Install / uninstall
/// - Install-state checks (`verifyBinary()`, `verifyClaude()`,
///   `checkHooksRegistered(agent:)`), consumed by `ConnectionDoctor`
///
/// # Back-compat with older Codex / older Claude
///
/// The registration is additive and idempotent. Older Codex versions that
/// don't know the `PermissionRequest` key will simply ignore it; other
/// keys (`PreToolUse`, `Stop`, etc.) have been supported for longer and
/// fail silently if unknown. Uninstalling removes only entries whose
/// `command` points at our binary.
///
/// # Living next to Masko for Mac
///
/// Masko for Mac registers the same agents' hooks with its own binary,
/// `~/.masko-desktop/hooks/hook-sender`. Ours is
/// `~/.masko-agent/hooks/hook-sender`, and an entry is ours only when its
/// command is exactly that path (optionally followed by arguments). Masko
/// for Mac's entries never match, so installing, repairing or removing
/// Masko Agent leaves them alone, and its matchers never match ours.
enum HookInstaller {

    // MARK: - Agent configuration

    struct AgentConfig {
        enum Schema {
            case nestedCommandHooks
            case directCommandHooks
        }

        let id: String
        let displayName: String
        let settingsPath: String
        /// Hook event names this agent supports. Codex uses 6 today; Claude
        /// uses more — see `claude.events`.
        let events: [String]
        /// Events that block the agent until the hook exits. PermissionRequest
        /// must block; everything else is fire-and-forget so the agent stays
        /// responsive.
        let blockingEvents: Set<String>
        /// Extra argv appended after the binary path in each hook's `command`
        /// string. Tells hook-sender which agent invoked it
        /// (e.g. `--source codex-cli`). Every agent passes one: Claude's own
        /// payloads carry a `source` field too (`SessionStart` sends
        /// `startup` / `resume` / `clear` / `compact`, `ConfigChange` sends
        /// the settings scope), so the payload field cannot identify the
        /// agent. hook-sender keeps the agent's value as `upstream_source`.
        let extraArgs: [String]
        /// Whether this agent's hook runtime supports the `async: true`
        /// flag. Claude does; Codex 0.124.0 warns "async hooks are not
        /// supported yet" and skips any entry with `async: true`
        /// (`codex-rs/hooks/src/engine/discovery.rs`). When false, the
        /// `async` key is omitted entirely. `hook-sender` keeps
        /// non-permission hooks bounded, with a shorter path for Cursor
        /// direct hooks because Cursor waits for command hooks to exit.
        let supportsAsyncFlag: Bool
        let schema: Schema
    }

    static let claude = AgentConfig(
        id: "claude-code",
        displayName: "Claude Code",
        settingsPath: NSHomeDirectory() + "/.claude/settings.json",
        events: [
            "PreToolUse",
            "PostToolUse",
            "PostToolUseFailure",
            "Stop",
            "StopFailure",
            "Notification",
            "SessionStart",
            "SessionEnd",
            "TaskCompleted",
            "PermissionRequest",
            "UserPromptSubmit",
            "SubagentStart",
            "SubagentStop",
            "PreCompact",
            "PostCompact",
            "ConfigChange",
            "TeammateIdle",
        ],
        blockingEvents: ["PermissionRequest"],
        extraArgs: ["--source", "claude-code"],
        supportsAsyncFlag: true,
        schema: .nestedCommandHooks
    )

    /// Hook config for an extra Claude account rooted at `configDir` - the
    /// directory the user points `CLAUDE_CONFIG_DIR` at. Identical to
    /// `claude` except for where settings.json lives. A relocated Claude
    /// reads ONLY its own `<configDir>/settings.json`, so hooks must be
    /// installed per account dir; the default `~/.claude` install never
    /// covers these sessions.
    static func claudeConfig(configDir: String) -> AgentConfig {
        AgentConfig(
            id: claude.id,
            displayName: claude.displayName,
            settingsPath: configDir + "/settings.json",
            events: claude.events,
            blockingEvents: claude.blockingEvents,
            extraArgs: claude.extraArgs,
            supportsAsyncFlag: claude.supportsAsyncFlag,
            schema: claude.schema
        )
    }

    /// Configs for every registered extra Claude account (default excluded).
    static var claudeExtraConfigs: [(account: ClaudeAccountRegistry.Account, config: AgentConfig)] {
        ClaudeAccountRegistry.extraAccounts.map { ($0, claudeConfig(configDir: $0.configDir)) }
    }

    /// Codex relocates its home via `CODEX_HOME` (mirrors
    /// `CodexSessionMonitor.defaultSessionsRoot`). Hardcoding `~/.codex` would
    /// install hooks where a relocated Codex never reads them.
    /// Caveat: a Finder-launched .app only sees `CODEX_HOME` if it was exported
    /// into the launch environment; a value set only in the user's shell rc is
    /// not visible here. This still beats hardcoding and matches the monitor.
    static var codexHome: String {
        codexHome(environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory())
    }

    /// The one rule for Codex's folder, shared by the hooks path, the MCP
    /// config path and the session log root so they never disagree.
    static func codexHome(environment: [String: String], home: String) -> String {
        if let value = environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            return value
        }
        return home + "/.codex"
    }

    static let codex = AgentConfig(
        id: "codex-cli",
        displayName: "Codex",
        settingsPath: codexHome + "/hooks.json",
        events: [
            "SessionStart",
            "UserPromptSubmit",
            "PreToolUse",
            "PermissionRequest",
            "PostToolUse",
            "PreCompact",
            "PostCompact",
            "SubagentStart",
            "SubagentStop",
            "Stop",
            "SessionEnd",
        ],
        blockingEvents: ["PermissionRequest"],
        extraArgs: ["--source", "codex-cli"],
        supportsAsyncFlag: false,
        schema: .nestedCommandHooks
    )

    static let cursor = AgentConfig(
        id: "cursor",
        displayName: "Cursor",
        settingsPath: NSHomeDirectory() + "/.cursor/hooks.json",
        events: [
            "workspaceOpen",
            "sessionStart",
            "beforeSubmitPrompt",
            "preToolUse",
            "postToolUse",
            "postToolUseFailure",
            "afterShellExecution",
            "afterMCPExecution",
            "afterFileEdit",
            "afterAgentResponse",
            "subagentStart",
            "subagentStop",
            "preCompact",
            "stop",
            "sessionEnd",
        ],
        blockingEvents: [],
        extraArgs: ["--source", "cursor"],
        supportsAsyncFlag: false,
        schema: .directCommandHooks
    )

    /// Events Masko once registered and must take back out of agents'
    /// settings. `WorktreeCreate` replaces Claude Code's own worktree
    /// creation and expects the hook to print the new path; hook-sender
    /// printed nothing, so every worktree failed with "no output".
    /// `WorktreeRemove` went with it. Every install and uninstall strips
    /// Masko's entries for these.
    static let retiredEvents = ["WorktreeCreate", "WorktreeRemove"]

    // MARK: - Public constants (back-compat)

    static let binaryPath = AppIdentity.hooksDirectoryPath + "/hook-sender"
    static let claudeSettingsPath: String = claude.settingsPath

    // MARK: - Types

    struct Check: Identifiable {
        enum Status: String { case ok, warning, error }
        let id: String
        let name: String
        var status: Status
        var message: String
        var canAutoFix: Bool
    }

    enum InstallError: Error, LocalizedError {
        case bundledBinaryNotFound
        /// The settings file exists but could not be read or parsed. We refuse
        /// to install in this case rather than overwrite (and destroy) the
        /// user's existing config.
        case settingsUnreadable(path: String)

        var errorDescription: String? {
            switch self {
            case .bundledBinaryNotFound:
                return "hook-sender binary not found in app bundle (packaging error)"
            case let .settingsUnreadable(path):
                return "Could not read \(path) - it exists but is not valid JSON. Not modifying it to avoid overwriting your settings."
            }
        }
    }

    // MARK: - Public API (Claude back-compat)

    /// True if our current hook binary is registered for Claude Code.
    static func isRegistered() -> Bool { isRegistered(agent: claude) }

    /// Register Claude Code hooks. No-op on Codex, use `installCodex()` for
    /// that.
    static func install() throws {
        setExplicitlyDisabled(false, agent: claude)
        try install(agent: claude)
    }

    /// Remove our hook entries from `~/.claude/settings.json`.
    static func uninstall() throws {
        try uninstall(agent: claude)
        setExplicitlyDisabled(true, agent: claude)
    }

    // MARK: - Public API (Codex)

    static func isCodexRegistered() -> Bool { isRegistered(agent: codex) }
    static func installCodex() throws {
        setExplicitlyDisabled(false, agent: codex)
        try install(agent: codex)
    }

    static func uninstallCodex() throws {
        try uninstall(agent: codex)
        setExplicitlyDisabled(true, agent: codex)
    }

    // MARK: - Public API (Cursor)

    static func isCursorRegistered() -> Bool { isRegistered(agent: cursor) }
    static func installCursor() throws {
        setExplicitlyDisabled(false, agent: cursor)
        try install(agent: cursor)
    }

    static func uninstallCursor() throws {
        try uninstall(agent: cursor)
        setExplicitlyDisabled(true, agent: cursor)
    }

    // MARK: - Public API (all agents)

    /// Startup policy for local/prod app launches.
    ///
    /// Connecting is the person's click, for every agent: a launch never
    /// connects one. It only refreshes the hooks of agents already
    /// connected, so they stay current after an app update and a connection
    /// survives reinstalling the app. Before, Claude Code was connected on
    /// every launch unless the person had disconnected it, so a new person
    /// found it connected in the tour's Connect step, clicked it to connect
    /// it, and disconnected it.
    @discardableResult
    static func syncLaunchHooks() throws -> Bool {
        let targets = launchSyncTargets(
            claudeRegistered: isRegistered(agent: claude),
            claudeDisabled: isExplicitlyDisabled(agent: claude),
            codexRegistered: isRegistered(agent: codex),
            cursorRegistered: isRegistered(agent: cursor),
            extraClaudeConfigs: claudeExtraConfigs.map(\.config)
        )
        for config in targets {
            try install(agent: config)
        }
        return !targets.isEmpty
    }

    /// Which agents the launch sync refreshes, in order. Pure. Claude, Codex
    /// and Cursor only when their hooks already exist (and, for Claude, the
    /// person did not disconnect it), and every extra Claude account
    /// (registry membership is the opt-in, so their hooks stay current after
    /// app updates).
    static func launchSyncTargets(
        claudeRegistered: Bool,
        claudeDisabled: Bool,
        codexRegistered: Bool,
        cursorRegistered: Bool,
        extraClaudeConfigs: [AgentConfig]
    ) -> [AgentConfig] {
        var targets: [AgentConfig] = []
        if claudeRegistered, !claudeDisabled { targets.append(claude) }
        if codexRegistered { targets.append(codex) }
        if cursorRegistered { targets.append(cursor) }
        return targets + extraClaudeConfigs
    }

    // MARK: - Generic install / uninstall

    static func isRegistered(agent: AgentConfig) -> Bool {
        registeredEvents(agent: agent)?.isEmpty == false
    }

    /// The agent's events whose hooks run our current binary, or nil when the
    /// settings file has no hooks map.
    static func registeredEvents(agent: AgentConfig) -> Set<String>? {
        guard let hooks = readHooksMap(settingsPath: agent.settingsPath) else { return nil }
        return Set(agent.events.filter { event in
            // A non-object element (agents reject it) does not hide the
            // entries next to it (invariant I16).
            guard let entries = (hooks[event] as? [Any])?.compactMap({ $0 as? [String: Any] }) else { return false }
            switch agent.schema {
            case .nestedCommandHooks:
                return entries.contains { entry in
                    guard let innerHooks = entry["hooks"] as? [[String: Any]] else { return false }
                    return innerHooks.contains { isCurrentCommand($0["command"] as? String) }
                }
            case .directCommandHooks:
                return entries.contains { isCurrentCommand($0["command"] as? String) }
            }
        })
    }

    static func install(agent: AgentConfig) throws {
        try ensureBinaryExists()
        let settings = try readSettings(settingsPath: agent.settingsPath)
        try writeSettings(installingHooks(in: settings, agent: agent), settingsPath: agent.settingsPath)
    }

    // Pure merge: linear in registered hooks, only runs during installation.
    // No per-event work, background tasks or additional filesystem reads.
    static func installingHooks(in original: [String: Any], agent: AgentConfig) -> [String: Any] {
        var settings = original
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        // A first install notes which top-level keys it adds, so uninstall
        // can take exactly those back out (invariant I16). A file that
        // already has our hooks says nothing about the original, so the
        // note from that first install is kept.
        if settings[addedKeysField] == nil, !hooks.values.contains(where: containsOwnedHook) {
            var added: [String] = []
            if !(settings["hooks"] is [String: Any]) { added.append("hooks") }
            if agent.schema == .directCommandHooks, settings["version"] == nil { added.append("version") }
            settings[addedKeysField] = added
        }
        if agent.schema == .directCommandHooks {
            settings["version"] = settings["version"] ?? 1
        }

        let commandString = commandString(for: agent)

        for event in agent.events {
            var entries = removingOwnedHooks(hooks[event] as? [Any] ?? [], schema: agent.schema)
            entries.append(hookEntry(for: agent, event: event, commandString: commandString))
            hooks[event] = entries
        }
        removeOwnedHooks(forRetiredEventsIn: &hooks, schema: agent.schema)

        settings["hooks"] = hooks
        return settings
    }

    private static func removeOwnedHooks(
        forRetiredEventsIn hooks: inout [String: Any],
        schema: AgentConfig.Schema
    ) {
        for event in retiredEvents {
            guard let existing = hooks[event] as? [Any] else { continue }
            let entries = removingOwnedHooks(existing, schema: schema)
            if entries.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = entries
            }
        }
    }

    static func uninstall(agent: AgentConfig) throws {
        guard var settings = try? readExistingSettings(settingsPath: agent.settingsPath),
              var hooks = settings["hooks"] as? [String: Any] else {
            return
        }

        for event in agent.events {
            guard let existing = hooks[event] as? [Any] else { continue }
            let entries = removingOwnedHooks(existing, schema: agent.schema)
            if entries.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = entries
            }
        }
        removeOwnedHooks(forRetiredEventsIn: &hooks, schema: agent.schema)

        // Without a note from the first install (an install by an older
        // version), an emptied hooks map goes and `version` stays.
        let addedPath = addedKeysPath(settingsPath: agent.settingsPath)
        let added = (try? Data(contentsOf: URL(fileURLWithPath: addedPath)))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String] }
        if hooks.isEmpty, added?.contains("hooks") ?? true {
            settings.removeValue(forKey: "hooks")
        } else {
            settings["hooks"] = hooks
        }
        // `version` only goes together with the hooks it was added for.
        if added?.contains("version") == true, settings["hooks"] == nil, settings["version"] as? Int == 1 {
            settings.removeValue(forKey: "version")
        }

        try writeSettings(settings, settingsPath: agent.settingsPath)
        try? FileManager.default.removeItem(atPath: addedPath)
    }

    /// The field of `installingHooks`' result that lists the top-level keys
    /// a first install added. `writeSettings` moves it into the file at
    /// `addedKeysPath`, so the agent never reads it.
    static let addedKeysField = "\u{0}masko-agent-added-keys"

    static func addedKeysPath(settingsPath: String) -> String {
        settingsPath + ".masko-agent-added"
    }

    /// True for an event list with an entry, direct or nested, that runs
    /// our binary.
    private static func containsOwnedHook(_ value: Any) -> Bool {
        (value as? [Any] ?? []).contains { element in
            guard let entry = element as? [String: Any] else { return false }
            let inner = entry["hooks"] as? [[String: Any]] ?? []
            return isCurrentCommand(entry["command"] as? String)
                || inner.contains { isCurrentCommand($0["command"] as? String) }
        }
    }

    /// Copy the compiled hook-sender binary from the app bundle to
    /// ~/.masko-agent/hooks/. No-op if the installed copy already has the
    /// same bytes. Runs at every launch before the local server starts, so
    /// an update always replaces an older hook-sender (for example one that
    /// does not send the API token yet) before it could be refused.
    ///
    /// Performance: reads both binaries (well under 1 MB each) once per
    /// launch and per repair.
    static func ensureBinaryExists() throws {
        guard let sourceURL = bundledBinaryURL() else {
            throw InstallError.bundledBinaryNotFound
        }
        try installBinary(from: sourceURL, to: URL(fileURLWithPath: binaryPath))
    }

    /// Copy `sourceURL` over `destURL` unless both hold the same bytes.
    /// The new copy is written beside the old one and renamed over it, so a
    /// hook that runs during the update never sees a half-written binary.
    static func installBinary(from sourceURL: URL, to destURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(
            at: destURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if isSameBinary(sourceURL, destURL), fm.isExecutableFile(atPath: destURL.path) {
            return
        }

        let staged = destURL.deletingLastPathComponent()
            .appendingPathComponent(".\(destURL.lastPathComponent).\(UUID().uuidString)")
        try fm.copyItem(at: sourceURL, to: staged)
        do {
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
            guard rename(staged.path, destURL.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? fm.removeItem(at: staged)
            throw error
        }

        print("[masko-agent] Installed \(destURL.lastPathComponent) binary from \(sourceURL.lastPathComponent)")
    }

    /// True when both files exist and hold the same bytes.
    static func isSameBinary(_ lhs: URL, _ rhs: URL) -> Bool {
        let fm = FileManager.default
        guard let lhsSize = (try? fm.attributesOfItem(atPath: lhs.path))?[.size] as? NSNumber,
              let rhsSize = (try? fm.attributesOfItem(atPath: rhs.path))?[.size] as? NSNumber,
              lhsSize == rhsSize else {
            return false
        }
        return fm.contentsEqual(atPath: lhs.path, andPath: rhs.path)
    }

    /// True if `cmd` points to our current hook binary, with or without
    /// trailing argv (`--source codex-cli` etc.).
    static func isCurrentCommand(_ cmd: String?) -> Bool {
        guard let cmd else { return false }
        let quoted = shellEscaped(binaryPath)
        return cmd == binaryPath
            || cmd.hasPrefix(binaryPath + " ")
            || cmd == quoted
            || cmd.hasPrefix(quoted + " ")
    }

    /// Masko Agent never shipped another hook command, so only the current
    /// binary counts as ours. There is deliberately no legacy pattern: Masko
    /// for Mac's old `hook-sender.sh` entries belong to Masko for Mac.
    /// An element that is not an object is not ours, so it stays.
    static func removingOwnedHooks(_ entries: [Any], schema: AgentConfig.Schema) -> [Any] {
        removingHooks(entries, schema: schema, where: isCurrentCommand)
    }

    /// `entries` without the hooks whose command matches. An entry left
    /// with no hook goes; an element that is not an object stays.
    static func removingHooks(
        _ entries: [Any], schema: AgentConfig.Schema, where matches: (String?) -> Bool
    ) -> [Any] {
        func owned(_ hook: [String: Any]) -> Bool {
            matches(hook["command"] as? String)
        }
        return entries.compactMap { element -> Any? in
            guard let entry = element as? [String: Any] else { return element }
            switch schema {
            case .directCommandHooks:
                return owned(entry) ? nil : entry
            case .nestedCommandHooks:
                guard let hooks = entry["hooks"] as? [[String: Any]], hooks.contains(where: owned) else {
                    return entry
                }
                let remaining = hooks.filter { !owned($0) }
                guard !remaining.isEmpty else { return nil }
                var preserved = entry
                preserved["hooks"] = remaining
                return preserved
            }
        }
    }

    // MARK: - Masko for Mac's leftovers

    /// Masko for Mac's hook command, as it wrote it into an agent's settings.
    static let maskoForMacHookPath = "/.masko-desktop/hooks/hook-sender"

    static func isMaskoForMacCommand(_ command: String?) -> Bool {
        command?.contains(maskoForMacHookPath) == true
    }

    /// True when a Claude config folder's settings still hold Masko for
    /// Mac's hooks.
    static func holdsMaskoForMacHooks(settingsPath: String) -> Bool {
        guard let hooks = (try? readExistingSettings(settingsPath: settingsPath))?["hooks"] as? [String: Any] else {
            return false
        }
        return hooks.values.contains { value in
            guard let entries = value as? [Any] else { return false }
            return removingHooks(entries, schema: claude.schema, where: isMaskoForMacCommand).count != entries.count
                || entries.contains { entry in
                    ((entry as? [String: Any])?["hooks"] as? [[String: Any]])?
                        .contains { isMaskoForMacCommand($0["command"] as? String) } == true
                }
        }
    }

    /// Removes Masko for Mac's hooks from a Claude config folder's settings
    /// and leaves every other hook. Only for a folder Masko for Mac no
    /// longer serves: it handed this Mac over, so each of these hooks calls
    /// an app that is gone, and a blocking one (a permission request) makes
    /// the agent wait for it.
    static func removeMaskoForMacHooks(settingsPath: String) throws {
        guard var settings = try? readExistingSettings(settingsPath: settingsPath),
              var hooks = settings["hooks"] as? [String: Any] else { return }
        for (event, value) in hooks {
            guard let entries = value as? [Any] else { continue }
            let kept = removingHooks(entries, schema: claude.schema, where: isMaskoForMacCommand)
            if kept.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = kept
            }
        }
        if hooks.isEmpty {
            settings.removeValue(forKey: "hooks")
        } else {
            settings["hooks"] = hooks
        }
        try writeSettings(settings, settingsPath: settingsPath)
    }

    // MARK: - Verification

    // Install-state checks are pure local: no network, no subprocess.
    // `ConnectionDoctor` picks which agents to check and owns runtime checks
    // (server health, delivery test, etc.).

    /// The hook binary every hook-based agent depends on.
    static func verifyBinary() -> [Check] {
        [checkBinaryInstalled(), checkBinaryUpToDate()]
    }

    /// Claude Code hooks for the default account and every extra account.
    static func verifyClaude() -> [Check] {
        [checkHooksRegistered(agent: claude)] + claudeExtraConfigs.map { account, config in
            checkHooksRegistered(
                agent: config,
                idSuffix: "_" + account.id,
                nameSuffix: " (\(account.label))"
            )
        }
    }

    private static func checkBinaryInstalled() -> Check {
        let fm = FileManager.default
        guard fm.fileExists(atPath: binaryPath) else {
            return Check(
                id: "binary_installed",
                name: "Agent link",
                status: .error,
                message: "Missing. Repair puts it back.",
                canAutoFix: true
            )
        }
        guard fm.isExecutableFile(atPath: binaryPath) else {
            return Check(
                id: "binary_installed",
                name: "Agent link",
                status: .warning,
                message: "There, but it cannot run. Repair fixes it.",
                canAutoFix: true
            )
        }
        return Check(
            id: "binary_installed",
            name: "Agent link",
            status: .ok,
            message: "Installed, the small program your agents run to reach Masko",
            canAutoFix: true
        )
    }

    private static func checkBinaryUpToDate() -> Check {
        guard let bundled = bundledBinaryURL() else {
            return Check(
                id: "binary_current",
                name: "Agent link version",
                status: .error,
                message: "Missing from this copy of Masko. Install Masko again.",
                canAutoFix: false
            )
        }
        if isSameBinary(bundled, URL(fileURLWithPath: binaryPath)) {
            return Check(
                id: "binary_current",
                name: "Agent link version",
                status: .ok,
                message: "Up to date",
                canAutoFix: true
            )
        }
        return Check(
            id: "binary_current",
            name: "Agent link version",
            status: .warning,
            message: "Not the one this Masko ships. Repair updates it.",
            canAutoFix: true
        )
    }

    static func checkHooksRegistered(
        agent: AgentConfig,
        idSuffix: String = "",
        nameSuffix: String = ""
    ) -> Check {
        let id = "hooks_registered_" + agent.id + idSuffix
        let name = "\(agent.displayName) connection\(nameSuffix)"
        guard let registered = registeredEvents(agent: agent) else {
            return Check(
                id: id,
                name: name,
                status: .error,
                message: "Not connected: nothing for Masko in \(agent.settingsPath). Repair connects it.",
                canAutoFix: true
            )
        }

        let missing = agent.events.count - registered.count

        if missing == 0 {
            return Check(
                id: id,
                name: name,
                status: .ok,
                message: "Connected, all \(agent.events.count) events",
                canAutoFix: true
            )
        }

        return Check(
            id: id,
            name: name,
            status: missing == agent.events.count ? .error : .warning,
            message: "Partly connected: \(missing) of \(agent.events.count) events missing. Repair fixes it.",
            canAutoFix: true
        )
    }

    // MARK: - Private helpers

    /// `commandString` lets the install loop build the command once for all
    /// events; tests omit it.
    static func hookEntry(
        for agent: AgentConfig,
        event: String,
        commandString: String? = nil
    ) -> [String: Any] {
        let commandString = commandString ?? Self.commandString(for: agent)
        let isAsync = !agent.blockingEvents.contains(event)
        switch agent.schema {
        case .nestedCommandHooks:
            let innerHook: [String: Any] = (isAsync && agent.supportsAsyncFlag)
                ? ["type": "command", "command": commandString, "async": true]
                : ["type": "command", "command": commandString]
            return [
                "matcher": "",
                "hooks": [innerHook],
            ]
        case .directCommandHooks:
            return [
                "type": "command",
                "command": commandString,
            ]
        }
    }

    static func commandString(for agent: AgentConfig) -> String {
        ([binaryPath] + agent.extraArgs).map(shellEscaped).joined(separator: " ")
    }

    /// The hook-sender command for an agent whose hooks live outside
    /// ``AgentConfig`` (Kimi Code, Grok Build).
    static func command(source: String) -> String {
        [binaryPath, "--source", source].map(shellEscaped).joined(separator: " ")
    }

    static func shellEscaped(_ value: String) -> String {
        // An empty word would vanish from the command line, so it is quoted.
        if !value.isEmpty, value.rangeOfCharacter(from: CharacterSet(charactersIn: " \t\n'\"\\$&;()<>|*?[]{}!`~#%^=")) == nil {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func disabledKey(for agent: AgentConfig) -> String {
        "integration.\(agent.id).hooksDisabled"
    }

    private static func isExplicitlyDisabled(agent: AgentConfig) -> Bool {
        disabledFlag(disabledKey(for: agent))
    }

    /// The user's "I disconnected this integration" flag. Every installer
    /// keeps its own historical key so stored opt-outs survive.
    static func disabledFlag(_ key: String) -> Bool {
        UserDefaults.app.bool(forKey: key)
    }

    static func setDisabledFlag(_ disabled: Bool, _ key: String) {
        UserDefaults.app.set(disabled, forKey: key)
    }

    /// Public guard for callers (e.g. the Connection Doctor) that must NOT
    /// auto-repair an integration the user deliberately disconnected.
    static func isExplicitlyDisabled(source: AgentSource) -> Bool {
        guard let agent = config(for: source) else { return false }
        return isExplicitlyDisabled(agent: agent)
    }

    /// Maps a session source to its hook config, for the agents masko installs.
    static func config(for source: AgentSource) -> AgentConfig? {
        switch source {
        case .claudeCode: return claude
        case .codex: return codex
        case .kimiCode: return nil
        case .grokBuild: return nil
        case .openCode: return nil
        case .cursor: return cursor
        case .hermes, .unknown: return nil
        }
    }

    private static func setExplicitlyDisabled(_ disabled: Bool, agent: AgentConfig) {
        setDisabledFlag(disabled, disabledKey(for: agent))
    }

    /// Locate the hook-sender binary shipped alongside Masko Agent.
    /// Dev (`swift build`): next to the main executable in `.build/release/`.
    /// Prod (.app bundle): `Contents/MacOS/`.
    private static func bundledBinaryURL() -> URL? {
        bundledHelperURL(named: "hook-sender")
    }

    /// A helper executable shipped beside the app's main executable
    /// (hook-sender, masko-agent-mcp), found the same way in dev and prod.
    static func bundledHelperURL(named name: String) -> URL? {
        let mainExePath = ProcessInfo.processInfo.arguments[0]
        let resolvedMainExe = URL(fileURLWithPath: mainExePath).standardized
        var candidates = [
            resolvedMainExe.deletingLastPathComponent().appendingPathComponent(name),
            Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(name),
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(name)"),
        ].compactMap { $0 }
        #if DEBUG
        // SwiftPM test bundles live below .build/debug, not beside helper
        // executables. Keep local integration installs testable without
        // weakening the signed-app lookup used in production.
        candidates.append(
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent(".build/debug/\(name)")
        )
        #endif
        return candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) })
    }

    private static func readHooksMap(settingsPath: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: settingsPath)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any] else {
            return nil
        }
        return hooks
    }

    /// Read settings for an install/merge. Distinguishes "file missing" (safe
    /// to start fresh, returns `[:]`) from "file exists but unreadable/invalid"
    /// (throws, so the caller ABORTS instead of overwriting the user's config).
    static func readSettings(settingsPath: String) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsPath) else { return [:] }
        let data = try Data(contentsOf: URL(fileURLWithPath: settingsPath))
        guard !data.isEmpty else { return [:] }
        // Any parse failure (malformed JSON) or a non-object root means the file
        // exists but we can't safely merge into it - abort rather than clobber.
        let parsed = try? JSONSerialization.jsonObject(with: data)
        guard let json = parsed as? [String: Any] else {
            throw InstallError.settingsUnreadable(path: settingsPath)
        }
        return json
    }

    private static func readExistingSettings(settingsPath: String) throws -> [String: Any] {
        let data = try Data(contentsOf: URL(fileURLWithPath: settingsPath))
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return json
    }

    static func writeSettings(_ settings: [String: Any], settingsPath: String) throws {
        var settings = settings
        let added = settings.removeValue(forKey: addedKeysField)
        let data = try JSONSerialization.data(
            withJSONObject: settings,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try writeIfChanged(data, toPath: settingsPath)
        if let added {
            try JSONSerialization.data(withJSONObject: added)
                .write(to: URL(fileURLWithPath: addedKeysPath(settingsPath: settingsPath)), options: .atomic)
        }
    }

    /// Writes an agent config file the safe way, for every installer.
    static func writeIfChanged(_ data: Data, toPath path: String) throws {
        let url = URL(fileURLWithPath: path)
        let existing = try? Data(contentsOf: url)

        // No-op if the file is already byte-identical, so we don't churn the
        // file (or its backup) on every launch.
        if existing == data { return }

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        // Back up the prior contents before overwriting (best-effort, atomic),
        // so even a logic error is recoverable.
        if let existing, !existing.isEmpty {
            // Not `.masko-bak`: that is Masko for Mac's backup of the same file.
            try? existing.write(to: URL(fileURLWithPath: path + ".masko-agent-bak"), options: [.atomic])
        }

        // Atomic write: Foundation writes to a temp file then renames into
        // place, so an interrupted write cannot truncate the settings file.
        try data.write(to: url, options: [.atomic])
    }
}
