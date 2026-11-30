import Foundation

/// Adds the local Masko MCP server to an agent's own MCP config, and takes
/// it out again, so an agent connected to the mascot can also call it
/// (status, diagnostics, add a mascot by link, say something, ask the
/// person a question).
///
/// Every agent gets the same stdio entry named `masko-agent` that runs the
/// bridge binary `~/.masko-agent/bin/masko-agent-mcp`. The bridge speaks MCP
/// on stdin/stdout and forwards to the app's local server.
///
/// Safety rules, the same as the hook installers:
/// - Only our `masko-agent` entry is ever written or removed. Every other
///   server and setting in the file stays as it was.
/// - A file is copied to `<file>.masko-agent-bak` before it changes, and is
///   written atomically.
/// - A file we cannot parse, or an entry named `masko-agent` that we did not
///   write, is left alone and reported as an error.
///
/// Config per agent (from each agent's MCP docs):
/// - Claude Code: `claude mcp add --scope user` when the CLI runs, else the
///   `mcpServers` object of `~/.claude.json` (where user scope lives).
/// - Codex: `[mcp_servers.masko-agent]` in `$CODEX_HOME/config.toml`.
/// - Cursor: `mcpServers` in `~/.cursor/mcp.json`.
/// - Kimi Code: `mcpServers` in `$KIMI_CODE_HOME/mcp.json` (`~/.kimi-code`).
/// - Grok Build: `[mcp_servers.masko-agent]` in `$GROK_HOME/config.toml`.
/// - OpenCode: `mcp` in `opencode.json` of its global config directory,
///   as `{ "type": "local", "command": [bridge] }`.
/// - Hermes: the top-level `mcp_servers` map of `~/.hermes/config.yaml`.
///   There is no YAML parser here, so we only add it as our own marked
///   block when the file has no `mcp_servers` key yet; otherwise the
///   person adds it by hand and we say so.
struct MascotMCPRegistrar: Sendable {
    /// The name of our entry in every agent's config.
    static let serverName = "masko-agent"
    /// Marks the TOML and YAML blocks we write, so we only ever remove ours.
    static let blockStart = "# >>> Masko Agent MCP (managed by Masko Agent, do not edit) >>>"
    static let blockEnd = "# <<< Masko Agent MCP <<<"
    static let backupSuffix = ".masko-agent-bak"

    /// Where the stdio bridge is installed.
    static var defaultBridgePath: String {
        AppIdentity.dataDirectory
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("masko-agent-mcp")
            .path
    }

    enum Outcome: Equatable, Sendable {
        /// Our entry was written.
        case registered
        /// Our entry was already there and current; nothing changed.
        case alreadyRegistered
        /// Our entry was removed.
        case removed
        /// There was no entry of ours to remove.
        case notRegistered
        /// The bridge is not installed yet, so nothing was written: an
        /// entry pointing at a missing program would make the agent report
        /// a broken server on every start.
        case bridgeMissing
    }

    enum RegistrationError: Error, LocalizedError, Equatable {
        case unreadableConfig(path: String)
        case occupiedEntry(path: String)
        case needsManualEdit(path: String)

        var errorDescription: String? {
            switch self {
            case let .unreadableConfig(path):
                return "Could not read \(path) as a config file, so it was left unchanged."
            case let .occupiedEntry(path):
                return "\(path) already has a \"\(MascotMCPRegistrar.serverName)\" server that Masko Agent did not add, so it was left unchanged."
            case let .needsManualEdit(path):
                return "\(path) already lists MCP servers; add \"\(MascotMCPRegistrar.serverName)\" there by hand."
            }
        }
    }

    /// How an agent stores its MCP servers.
    enum ConfigFormat: Equatable, Sendable {
        /// Claude Code's `~/.claude.json`: top-level `mcpServers`.
        case claudeUserJSON(path: String)
        /// `{ "mcpServers": { name: { command, args } } }` (Cursor, Kimi Code).
        case mcpServersJSON(path: String)
        /// `[mcp_servers.<name>]` tables (Codex, Grok Build).
        case mcpServersTOML(path: String)
        /// OpenCode's `{ "mcp": { name: { type: "local", command: [...] } } }`.
        case openCodeJSON(path: String)
        /// Hermes' top-level `mcp_servers:` YAML map.
        case hermesYAML(path: String)
    }

    var homeDirectory: String
    var environment: [String: String]
    var bridgePath: String
    /// When true (the app), nothing is written while the bridge is missing.
    var requiresInstalledBridge: Bool
    /// The `claude` CLI, when it is installed.
    var claudeExecutable: @Sendable () -> String?
    /// Runs a short command; returns its exit status.
    var runCommand: @Sendable (_ executable: String, _ arguments: [String]) throws -> Int32

    static var live: MascotMCPRegistrar {
        MascotMCPRegistrar(
            homeDirectory: NSHomeDirectory(),
            environment: ProcessInfo.processInfo.environment,
            bridgePath: defaultBridgePath,
            requiresInstalledBridge: true,
            claudeExecutable: {
                LocalBinaryResolver.resolve(
                    "claude",
                    explicitPaths: [
                        NSHomeDirectory() + "/.local/bin/claude",
                        NSHomeDirectory() + "/.claude/local/claude",
                    ]
                )
            },
            runCommand: { executable, arguments in
                try SafeProcessRunner.run(
                    executablePath: executable,
                    arguments: arguments,
                    timeout: 15
                ).terminationStatus
            }
        )
    }

    // MARK: - Where each agent keeps its servers

    func configFormat(for target: AgentConnectionTarget) -> ConfigFormat {
        switch target {
        case .claudeCode:
            return .claudeUserJSON(path: homeDirectory + "/.claude.json")
        case .codex:
            return .mcpServersTOML(path: HookInstaller.codexHome(environment: environment, home: homeDirectory) + "/config.toml")
        case .cursor:
            return .mcpServersJSON(path: homeDirectory + "/.cursor/mcp.json")
        case .kimiCode:
            return .mcpServersJSON(path: directory("KIMI_CODE_HOME", default: ".kimi-code") + "/mcp.json")
        case .grokBuild:
            return .mcpServersTOML(path: directory("GROK_HOME", default: ".grok") + "/config.toml")
        case .openCode:
            let root: String
            if let explicit = nonEmpty(environment["OPENCODE_CONFIG_DIR"]) {
                root = explicit
            } else {
                root = (nonEmpty(environment["XDG_CONFIG_HOME"]) ?? homeDirectory + "/.config") + "/opencode"
            }
            return .openCodeJSON(path: root + "/opencode.json")
        case .hermes:
            return .hermesYAML(path: directory("HERMES_HOME", default: ".hermes") + "/config.yaml")
        }
    }

    // MARK: - Public API

    /// Adds or refreshes our entry for `target`.
    @discardableResult
    func registerMascotMCP(for target: AgentConnectionTarget) throws -> Outcome {
        if requiresInstalledBridge, !FileManager.default.isExecutableFile(atPath: bridgePath) {
            return .bridgeMissing
        }
        // Checked first so a current entry never rewrites (and reformats)
        // the person's file.
        if try isMascotMCPRegistered(for: target) { return .alreadyRegistered }
        let format = configFormat(for: target)
        if case .claudeUserJSON = format, let claude = claudeExecutable() {
            // An entry of ours with an old path has to go first: `mcp add`
            // refuses a name that exists.
            if try hasEntry(in: format) {
                _ = try? runCommand(claude, ["mcp", "remove", "--scope", "user", Self.serverName])
            }
            let status = try? runCommand(
                claude,
                ["mcp", "add", "--scope", "user", Self.serverName, "--", bridgePath]
            )
            if status == 0 { return .registered }
            // The CLI can fail from a GUI app (no `node` on PATH for an npm
            // install); the user config is the same place it writes.
        }
        return try writeEntry(in: format)
    }

    /// Removes our entry for `target`, if there is one.
    @discardableResult
    func unregisterMascotMCP(for target: AgentConnectionTarget) throws -> Outcome {
        let format = configFormat(for: target)
        guard try hasEntry(in: format) else { return .notRegistered }
        if case .claudeUserJSON = format, let claude = claudeExecutable(),
           (try? runCommand(claude, ["mcp", "remove", "--scope", "user", Self.serverName])) == 0 {
            return .removed
        }
        return try removeEntry(in: format)
    }

    /// True when our entry is there and runs the current bridge path.
    func isMascotMCPRegistered(for target: AgentConnectionTarget) throws -> Bool {
        let format = configFormat(for: target)
        switch format {
        case let .claudeUserJSON(path), let .mcpServersJSON(path):
            guard let root = try readJSON(path),
                  let entry = (root["mcpServers"] as? [String: Any])?[Self.serverName] as? [String: Any] else {
                return false
            }
            return entry["command"] as? String == bridgePath
        case let .openCodeJSON(path):
            guard let root = try readJSON(path),
                  let entry = (root["mcp"] as? [String: Any])?[Self.serverName] as? [String: Any] else {
                return false
            }
            return entry["command"] as? [String] == [bridgePath]
        case let .mcpServersTOML(path), let .hermesYAML(path):
            guard let text = try readText(path), let block = Self.managedBlock(in: text) else { return false }
            return block == managedBlockText(for: format)
        }
    }

    // MARK: - Writing

    private func writeEntry(in format: ConfigFormat) throws -> Outcome {
        switch format {
        case let .claudeUserJSON(path), let .mcpServersJSON(path):
            var root = try readJSON(path) ?? [:]
            var servers = root["mcpServers"] as? [String: Any] ?? [:]
            if let existing = servers[Self.serverName] {
                guard isOurJSONEntry(existing) else { throw RegistrationError.occupiedEntry(path: path) }
            }
            let entry: [String: Any]
            if case .claudeUserJSON = format {
                entry = ["type": "stdio", "command": bridgePath, "args": [String](), "env": [String: String]()]
            } else {
                entry = ["command": bridgePath, "args": [String]()]
            }
            servers[Self.serverName] = entry
            root["mcpServers"] = servers
            return try writeJSON(root, to: path) ? .registered : .alreadyRegistered
        case let .openCodeJSON(path):
            var root = try readJSON(path) ?? [:]
            var servers = root["mcp"] as? [String: Any] ?? [:]
            if let existing = servers[Self.serverName] {
                guard isOurJSONEntry(existing) else { throw RegistrationError.occupiedEntry(path: path) }
            }
            servers[Self.serverName] = ["type": "local", "command": [bridgePath], "enabled": true]
            root["mcp"] = servers
            return try writeJSON(root, to: path) ? .registered : .alreadyRegistered
        case let .mcpServersTOML(path):
            let text = try readText(path) ?? ""
            let rest = Self.removingManagedBlock(from: text)
            if Self.tomlHasUnmanagedEntry(rest) { throw RegistrationError.occupiedEntry(path: path) }
            return try writeText(Self.appending(managedBlockText(for: format), to: rest), to: path)
                ? .registered : .alreadyRegistered
        case let .hermesYAML(path):
            let text = try readText(path) ?? ""
            let rest = Self.removingManagedBlock(from: text)
            if Self.yamlHasTopLevelKey("mcp_servers", in: rest) { throw RegistrationError.needsManualEdit(path: path) }
            return try writeText(Self.appending(managedBlockText(for: format), to: rest), to: path)
                ? .registered : .alreadyRegistered
        }
    }

    private func removeEntry(in format: ConfigFormat) throws -> Outcome {
        switch format {
        case let .claudeUserJSON(path), let .mcpServersJSON(path):
            guard var root = try readJSON(path), var servers = root["mcpServers"] as? [String: Any] else {
                return .notRegistered
            }
            servers.removeValue(forKey: Self.serverName)
            root["mcpServers"] = servers
            return try writeJSON(root, to: path) ? .removed : .notRegistered
        case let .openCodeJSON(path):
            guard var root = try readJSON(path), var servers = root["mcp"] as? [String: Any] else {
                return .notRegistered
            }
            servers.removeValue(forKey: Self.serverName)
            if servers.isEmpty { root.removeValue(forKey: "mcp") } else { root["mcp"] = servers }
            return try writeJSON(root, to: path) ? .removed : .notRegistered
        case let .mcpServersTOML(path), let .hermesYAML(path):
            guard let text = try readText(path) else { return .notRegistered }
            return try writeText(Self.removingManagedBlock(from: text), to: path) ? .removed : .notRegistered
        }
    }

    /// True when our entry exists, whatever path it points at. An entry
    /// named `masko-agent` that we did not write does not count.
    private func hasEntry(in format: ConfigFormat) throws -> Bool {
        switch format {
        case let .claudeUserJSON(path), let .mcpServersJSON(path):
            guard let entry = (try readJSON(path)?["mcpServers"] as? [String: Any])?[Self.serverName] else { return false }
            return isOurJSONEntry(entry)
        case let .openCodeJSON(path):
            guard let entry = (try readJSON(path)?["mcp"] as? [String: Any])?[Self.serverName] else { return false }
            return isOurJSONEntry(entry)
        case let .mcpServersTOML(path), let .hermesYAML(path):
            guard let text = try readText(path) else { return false }
            return Self.managedBlock(in: text) != nil
        }
    }

    /// JSON has no comments to mark our entry with, so ours is the one that
    /// runs a `masko-agent-mcp` bridge.
    private func isOurJSONEntry(_ entry: Any) -> Bool {
        guard let entry = entry as? [String: Any] else { return false }
        let command = (entry["command"] as? String) ?? (entry["command"] as? [String])?.first
        guard let command else { return false }
        return command == bridgePath || command.hasSuffix("/masko-agent-mcp")
    }

    func managedBlockText(for format: ConfigFormat) -> String {
        let quoted = Self.quoted(bridgePath)
        switch format {
        case .hermesYAML:
            return """
            \(Self.blockStart)
            mcp_servers:
              \(Self.serverName):
                command: \(quoted)
                args: []
            \(Self.blockEnd)
            """
        default:
            return """
            \(Self.blockStart)
            [mcp_servers.\(Self.serverName)]
            command = \(quoted)
            args = []
            \(Self.blockEnd)
            """
        }
    }

    // MARK: - Text blocks

    static func managedBlock(in text: String) -> String? {
        guard let start = text.range(of: blockStart),
              let end = text.range(of: blockEnd, range: start.upperBound..<text.endIndex) else { return nil }
        return String(text[start.lowerBound..<end.upperBound])
    }

    static func removingManagedBlock(from text: String) -> String {
        guard let start = text.range(of: blockStart),
              let end = text.range(of: blockEnd, range: start.upperBound..<text.endIndex) else { return text }
        var upper = end.upperBound
        if upper < text.endIndex, text[upper] == "\n" { upper = text.index(after: upper) }
        // Also the one blank line `appending` put before the block, and only
        // that one: the person's own blank lines stay, so removing the block
        // gives back the text it was appended to (invariant I19).
        // A Character compare, so a "\r\n" line end before it counts too.
        var lower = start.lowerBound
        let before = text[..<lower]
        if before.last == "\n", before.dropLast().last?.isNewline == true { lower = text.index(before: lower) }
        var result = text
        result.removeSubrange(lower..<upper)
        return result
    }

    /// Our block goes last: in TOML a table runs to the next header, so
    /// anything after it would land inside our table.
    static func appending(_ block: String, to text: String) -> String {
        var result = text
        if !result.isEmpty {
            // `last` is a Character, so "\r\n" counts as a line end.
            if result.last?.isNewline != true { result += "\n" }
            result += "\n"
        }
        return result + block + "\n"
    }

    /// An `[mcp_servers.masko-agent]` table (or a `masko-agent` key under
    /// `[mcp_servers]`) outside our block.
    static func tomlHasUnmanagedEntry(_ text: String) -> Bool {
        var inServersTable = false
        // Any line end: "\r\n" is one Character and never equals "\n".
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine
                .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                let name = line.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                let normalized = name.replacingOccurrences(of: "\"", with: "")
                if normalized == "mcp_servers.\(serverName)" || normalized.hasPrefix("mcp_servers.\(serverName).") {
                    return true
                }
                inServersTable = normalized == "mcp_servers"
                continue
            }
            if line.hasPrefix("mcp_servers.\(serverName)") || line.hasPrefix("mcp_servers.\"\(serverName)\"") {
                return true
            }
            if inServersTable {
                let key = line.split(separator: "=", maxSplits: 1).first?
                    .trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: "\"", with: "")
                if key == serverName || key?.hasPrefix("\(serverName).") == true { return true }
            }
        }
        return false
    }

    /// `key:` at the start of a line, quoted or not, with any spaces before
    /// the colon (`mcp_servers :` is the same key), whatever the line ends.
    static func yamlHasTopLevelKey(_ key: String, in text: String) -> Bool {
        text.split(whereSeparator: \.isNewline).contains { line in
            for spelling in [key, "\"\(key)\"", "'\(key)'"] where line.hasPrefix(spelling) {
                if line.dropFirst(spelling.count).drop(while: { $0 == " " || $0 == "\t" }).first == ":" {
                    return true
                }
            }
            return false
        }
    }

    /// A double-quoted string valid in both TOML and YAML.
    static func quoted(_ value: String) -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            // Control characters and line separators cannot stand raw in a
            // TOML basic string, and YAML would fold them.
            case "\u{00}"..."\u{1F}", "\u{7F}", "\u{85}", "\u{2028}", "\u{2029}":
                let hex = String(scalar.value, radix: 16, uppercase: true)
                escaped += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            default:
                escaped.unicodeScalars.append(scalar)
            }
        }
        return "\"" + escaped + "\""
    }

    // MARK: - Files

    private func directory(_ variable: String, default name: String) -> String {
        nonEmpty(environment[variable]) ?? homeDirectory + "/" + name
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    /// nil when the file does not exist; throws when it exists but is not a
    /// JSON object (JSONC with comments included), so it is never replaced.
    private func readJSON(_ path: String) throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let data = FileManager.default.contents(atPath: path) else {
            throw RegistrationError.unreadableConfig(path: path)
        }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RegistrationError.unreadableConfig(path: path)
        }
        return object
    }

    private func readText(_ path: String) throws -> String? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw RegistrationError.unreadableConfig(path: path)
        }
        return text
    }

    /// Returns false when the file already had these bytes.
    private func writeJSON(_ object: [String: Any], to path: String) throws -> Bool {
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        return try write(data + Data("\n".utf8), to: path)
    }

    private func writeText(_ text: String, to path: String) throws -> Bool {
        try write(Data(text.utf8), to: path)
    }

    private func write(_ data: Data, to path: String) throws -> Bool {
        let url = URL(fileURLWithPath: path)
        let existing = FileManager.default.contents(atPath: path)
        if existing == data { return false }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if let existing {
            try existing.write(to: URL(fileURLWithPath: path + Self.backupSuffix), options: .atomic)
        }
        try data.write(to: url, options: .atomic)
        return true
    }
}
