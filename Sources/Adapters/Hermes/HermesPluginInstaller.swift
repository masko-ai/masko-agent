import Foundation

/// Installs and verifies the Masko observer plugin for Hermes Agent.
///
/// Hermes uses Python plugins under `~/.hermes/plugins`, not Masko's
/// hook-sender binary. Keep this separate from `HookInstaller` so the
/// setup UI can present the right mental model and diagnostics can check
/// the right files.
enum HermesPluginInstaller {
    /// Not `masko`: that is Masko for Mac's plugin. A distinct name keeps
    /// the two apps' plugins, enable entries and uninstalls apart.
    static let pluginName = "masko-agent"
    static let hermesPluginsDir = NSHomeDirectory() + "/.hermes/plugins"
    static let installedPluginDir = hermesPluginsDir + "/" + pluginName
    static var tokenFile: String { HTTPTokenFile.path }

    struct Status: Equatable {
        let hermesAvailable: Bool
        let pluginFilesInstalled: Bool
        let pluginCurrent: Bool
        let pluginEnabled: Bool
        let tokenCurrent: Bool

        var registered: Bool {
            hermesAvailable && pluginFilesInstalled && pluginCurrent && pluginEnabled && tokenCurrent
        }

        var hasLocalFootprint: Bool {
            pluginFilesInstalled || pluginEnabled || tokenCurrent
        }

        var hasPluginFootprint: Bool {
            pluginFilesInstalled || pluginEnabled
        }

        var canRepairExistingInstall: Bool {
            hermesAvailable && hasPluginFootprint
        }

    }

    enum InstallError: LocalizedError {
        case hermesBinaryNotFound
        case bundledPluginNotFound
        case enableFailed(String)
        case disableFailed(String)
        case removeFailed(String)

        var errorDescription: String? {
            switch self {
            case .hermesBinaryNotFound:
                return "Hermes was not found on this Mac."
            case .bundledPluginNotFound:
                return "The bundled Masko Hermes plugin is missing from the app."
            case .enableFailed(let detail):
                return detail.isEmpty
                    ? "Hermes could not enable the Masko plugin."
                    : "Hermes could not enable the Masko plugin: \(detail)"
            case .disableFailed(let detail):
                return detail.isEmpty
                    ? "Hermes could not disable the Masko plugin."
                    : "Hermes could not disable the Masko plugin: \(detail)"
            case .removeFailed(let detail):
                return detail.isEmpty
                    ? "Masko could not remove the Hermes plugin files."
                    : "Masko could not remove the Hermes plugin files: \(detail)"
            }
        }
    }

    static func status() -> Status {
        Status(
            hermesAvailable: isHermesAvailable(),
            pluginFilesInstalled: isInstalled(),
            pluginCurrent: isPluginCurrent(),
            pluginEnabled: isEnabled(),
            tokenCurrent: isTokenWritten()
        )
    }

    static func isHermesAvailable() -> Bool {
        hermesExecutableURL() != nil
    }

    static func isInstalled() -> Bool {
        FileManager.default.fileExists(atPath: installedPluginDir + "/plugin.yaml")
            && FileManager.default.fileExists(atPath: installedPluginDir + "/__init__.py")
    }

    static func isPluginCurrent() -> Bool {
        guard let installedVersion = pluginVersion(atPath: installedPluginDir + "/plugin.yaml"),
              let bundledURL = bundledPluginURL(),
              let bundledVersion = pluginVersion(
                atPath: bundledURL.appendingPathComponent("plugin.yaml").path
              ) else {
            return false
        }
        return installedVersion == bundledVersion
    }

    static func pluginVersion(in manifest: String) -> String? {
        for line in manifest.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("version:") else { continue }
            let value = trimmed.dropFirst("version:".count)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return value.isEmpty ? nil : value
        }
        return nil
    }

    static func isTokenWritten() -> Bool {
        HTTPTokenFile.isCurrent()
    }

    static func isEnabled() -> Bool {
        guard let config = try? String(contentsOfFile: NSHomeDirectory() + "/.hermes/config.yaml", encoding: .utf8) else {
            return false
        }
        let pluginConfig = pluginConfig(in: config)
        return pluginConfig.enabled.contains(pluginName) && !pluginConfig.disabled.contains(pluginName)
    }

    static func isRegistered() -> Bool {
        status().registered
    }

    static func install() throws {
        guard let hermesURL = hermesExecutableURL() else {
            throw InstallError.hermesBinaryNotFound
        }
        guard let sourceURL = bundledPluginURL() else {
            throw InstallError.bundledPluginNotFound
        }

        let fm = FileManager.default
        try fm.createDirectory(atPath: hermesPluginsDir, withIntermediateDirectories: true)
        let tempDir = hermesPluginsDir + "/.\(pluginName).installing"
        let backupDir = installedPluginDir + ".bak"
        var movedExistingPlugin = false

        do {
            try? fm.removeItem(atPath: tempDir)
            try? fm.removeItem(atPath: backupDir)
            try fm.copyItem(at: sourceURL, to: URL(fileURLWithPath: tempDir))

            if fm.fileExists(atPath: installedPluginDir) {
                try fm.moveItem(atPath: installedPluginDir, toPath: backupDir)
                movedExistingPlugin = true
            }
            try fm.moveItem(atPath: tempDir, toPath: installedPluginDir)
            try writeTokenFile()

            let result = runHermes(arguments: ["plugins", "enable", pluginName], executableURL: hermesURL)
            guard result.exitCode == 0 else {
                throw InstallError.enableFailed(result.output)
            }

            try? fm.removeItem(atPath: backupDir)
        } catch {
            restoreInstallBackup(
                fileManager: fm,
                backupDir: backupDir,
                tempDir: tempDir,
                movedExistingPlugin: movedExistingPlugin
            )
            throw error
        }
    }

    /// The token file stays by default: hook-sender and the OpenCode plugin
    /// read the same file.
    static func uninstall(removeTokenFile: Bool = false) throws {
        var disableError: String?
        if let hermesURL = hermesExecutableURL() {
            let result = runHermes(arguments: ["plugins", "disable", pluginName], executableURL: hermesURL)
            if result.exitCode != 0 {
                disableError = result.output
                try? removePluginFromConfigFile()
            }
        } else if isEnabled() {
            try? removePluginFromConfigFile()
        }

        do {
            if FileManager.default.fileExists(atPath: installedPluginDir) {
                try FileManager.default.removeItem(atPath: installedPluginDir)
            }
            if removeTokenFile, FileManager.default.fileExists(atPath: tokenFile) {
                try FileManager.default.removeItem(atPath: tokenFile)
            }
        } catch {
            throw InstallError.removeFailed(error.localizedDescription)
        }

        if isEnabled() {
            if let disableError {
                throw InstallError.disableFailed(disableError)
            }
            throw InstallError.hermesBinaryNotFound
        }
    }

    static func verify() -> [HookInstaller.Check] {
        let currentStatus = status()
        let canRepairExistingInstall = currentStatus.canRepairExistingInstall
        return [
            HookInstaller.Check(
                id: "hermes_binary",
                name: "Hermes app",
                status: currentStatus.hermesAvailable ? .ok : .warning,
                message: currentStatus.hermesAvailable ? "Hermes detected" : "Hermes was not found on PATH",
                canAutoFix: false
            ),
            HookInstaller.Check(
                id: "hermes_plugin_installed",
                name: "Hermes plugin",
                status: currentStatus.pluginFilesInstalled && currentStatus.pluginCurrent ? .ok : .warning,
                message: {
                    if !currentStatus.pluginFilesInstalled {
                        return "Masko plugin is not installed"
                    }
                    return currentStatus.pluginCurrent
                        ? "Installed at ~/.hermes/plugins/\(pluginName)"
                        : "Masko plugin update required"
                }(),
                canAutoFix: canRepairExistingInstall
            ),
            HookInstaller.Check(
                id: "hermes_plugin_enabled",
                name: "Hermes plugin turned on",
                status: currentStatus.pluginEnabled ? .ok : .warning,
                message: currentStatus.pluginEnabled ? "Enabled in Hermes config" : "Run `hermes plugins enable \(pluginName)`",
                canAutoFix: canRepairExistingInstall
            ),
            HookInstaller.Check(
                id: "hermes_token_file",
                name: "Hermes key for Masko",
                status: currentStatus.tokenCurrent ? .ok : .warning,
                message: currentStatus.tokenCurrent ? "Up to date" : "Missing or old. Repair renews it.",
                canAutoFix: canRepairExistingInstall
            ),
        ]
    }

    /// The token file is shared with hook-sender and the other plugins;
    /// ``HTTPTokenFile`` owns its location and permissions.
    private static func writeTokenFile() throws {
        try HTTPTokenFile.writeCurrent()
    }

    private static func pluginVersion(atPath path: String) -> String? {
        guard let manifest = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        return pluginVersion(in: manifest)
    }

    private static func bundledPluginURL() -> URL? {
        let candidates = [
            Bundle.module.url(forResource: pluginName, withExtension: nil, subdirectory: "HermesPlugin"),
            Bundle.module.resourceURL?.appendingPathComponent("HermesPlugin/\(pluginName)"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Sources/Resources/HermesPlugin/\(pluginName)"),
        ]
        return candidates.compactMap { $0 }.first { url in
            FileManager.default.fileExists(atPath: url.appendingPathComponent("plugin.yaml").path)
        }
    }

    private static func hermesExecutableURL() -> URL? {
        LocalBinaryResolver.resolve(
            "hermes",
            explicitPaths: [
                "/opt/homebrew/bin/hermes",
                "/usr/local/bin/hermes",
                NSHomeDirectory() + "/.local/bin/hermes",
            ]
        ).map(URL.init(fileURLWithPath:))
    }

    private static func runHermes(arguments: [String], executableURL: URL) -> (exitCode: Int32, output: String) {
        do {
            let result = try SafeProcessRunner.run(
                executablePath: executableURL.path,
                arguments: arguments,
                timeout: 15
            )
            let detail = [result.stderr, result.stdout]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            return (result.terminationStatus, detail)
        } catch {
            return (1, error.localizedDescription)
        }
    }

    /// What one config.yaml line is, as far as the `plugins:` lists go.
    private enum PluginConfigLine {
        /// `enabled:` or `disabled:` directly under `plugins:`. An inline
        /// `[a, b]` list is complete on this line; `code` is the line
        /// without its comment.
        case listHeader(list: String, isInline: Bool, code: String)
        /// A `- name` item of a block list.
        case listItem(list: String, plugin: String)
        case other
    }

    /// One indentation walk over config.yaml shared by the reader and the
    /// remover, so both always agree on which lines are plugin lists. Blank
    /// lines never end a list.
    private static func pluginConfigLines(_ config: String) -> [(raw: String, kind: PluginConfigLine)] {
        var lines: [(raw: String, kind: PluginConfigLine)] = []
        var pluginsIndent: Int?
        var directChildIndent: Int?
        var activeList: String?
        var activeListIndent: Int?

        for rawLine in config.components(separatedBy: .newlines) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let indent = line.prefix { $0 == " " || $0 == "\t" }.count
            var kind = PluginConfigLine.other
            defer { lines.append((rawLine, kind)) }
            guard !trimmed.isEmpty else { continue }

            if trimmed == "plugins:" {
                pluginsIndent = indent
                directChildIndent = nil
                activeList = nil
                activeListIndent = nil
                continue
            }
            guard let currentPluginsIndent = pluginsIndent else { continue }
            if indent <= currentPluginsIndent {
                pluginsIndent = nil
                continue
            }
            if directChildIndent == nil {
                directChildIndent = indent
            }
            if let currentListIndent = activeListIndent, indent <= currentListIndent, !trimmed.hasPrefix("- ") {
                activeList = nil
                activeListIndent = nil
            }

            if indent == directChildIndent,
               trimmed.hasPrefix("enabled:") || trimmed.hasPrefix("disabled:") {
                let list = trimmed.hasPrefix("enabled:") ? "enabled" : "disabled"
                let isInline = trimmed.contains("[")
                kind = .listHeader(list: list, isInline: isInline, code: trimmed)
                activeList = isInline ? nil : list
                activeListIndent = isInline ? nil : indent
                continue
            }

            if let activeList, trimmed.hasPrefix("- ") {
                let plugin = String(trimmed.dropFirst(2))
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                if !plugin.isEmpty {
                    kind = .listItem(list: activeList, plugin: plugin)
                }
            }
        }
        return lines
    }

    static func pluginConfig(in config: String) -> (enabled: Set<String>, disabled: Set<String>) {
        var plugins: [String: Set<String>] = ["enabled": [], "disabled": []]
        for line in pluginConfigLines(config) {
            switch line.kind {
            case let .listHeader(list, _, code):
                plugins[list, default: []].formUnion(inlinePlugins(from: code))
            case let .listItem(list, plugin):
                plugins[list, default: []].insert(plugin)
            case .other:
                break
            }
        }
        return (plugins["enabled"] ?? [], plugins["disabled"] ?? [])
    }

    static func configRemovingPlugin(_ config: String) -> String {
        pluginConfigLines(config).compactMap { line -> String? in
            switch line.kind {
            case let .listHeader(list, isInline, _) where isInline:
                return inlineListRemovingPlugin(from: line.raw, key: list)
            case let .listItem(_, plugin) where plugin == pluginName:
                return nil
            default:
                return line.raw
            }
        }.joined(separator: "\n")
    }

    private static func inlinePlugins(from line: String) -> [String] {
        guard let start = line.firstIndex(of: "["),
              let end = line.lastIndex(of: "]"),
              start < end else {
            return []
        }
        return line[line.index(after: start)..<end].split(separator: ",").compactMap { value in
            let plugin = value.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            return plugin.isEmpty ? nil : plugin
        }
    }

    private static func inlineListRemovingPlugin(from line: String, key: String) -> String {
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })
        let plugins = inlinePlugins(from: line).filter { $0 != pluginName }
        return "\(indent)\(key): [\(plugins.sorted().joined(separator: ", "))]"
    }

    private static func removePluginFromConfigFile() throws {
        let configURL = URL(fileURLWithPath: NSHomeDirectory() + "/.hermes/config.yaml")
        let config = try String(contentsOf: configURL, encoding: .utf8)
        let updated = configRemovingPlugin(config)
        guard updated != config else { return }
        try updated.write(to: configURL, atomically: true, encoding: .utf8)
    }

    private static func restoreInstallBackup(
        fileManager fm: FileManager,
        backupDir: String,
        tempDir: String,
        movedExistingPlugin: Bool
    ) {
        try? fm.removeItem(atPath: tempDir)
        try? fm.removeItem(atPath: installedPluginDir)
        if movedExistingPlugin, fm.fileExists(atPath: backupDir) {
            try? fm.moveItem(atPath: backupDir, toPath: installedPluginDir)
        }

        // The token file is left as written: it always holds the current
        // token, which hook-sender and the OpenCode plugin also read.
    }
}
