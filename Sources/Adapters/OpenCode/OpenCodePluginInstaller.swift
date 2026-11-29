import Foundation

/// Installs Masko's global OpenCode plugin and the shared local API token.
///
/// OpenCode discovers JavaScript plugins in its global `plugins` directory.
/// Masko Agent owns only `masko-agent.js` and refuses to overwrite a file
/// that does not contain its managed marker. Masko for Mac's
/// `masko-desktop.js` sits beside it, carries a different marker, and is
/// never touched, so both apps can be connected to OpenCode at once.
enum OpenCodePluginInstaller {
    static let pluginVersion = "1.0.0"
    static let pluginFileName = "masko-agent.js"
    static let managedMarker = "Masko Agent managed OpenCode plugin."

    static var pluginsDirectory: String {
        let environment = ProcessInfo.processInfo.environment
        if let explicit = nonEmpty(environment["OPENCODE_CONFIG_DIR"]) {
            return URL(fileURLWithPath: explicit).appendingPathComponent("plugins").path
        }
        let configRoot = nonEmpty(environment["XDG_CONFIG_HOME"])
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config").path
        return URL(fileURLWithPath: configRoot)
            .appendingPathComponent("opencode/plugins").path
    }

    static var installedPluginPath: String {
        URL(fileURLWithPath: pluginsDirectory).appendingPathComponent(pluginFileName).path
    }

    struct Status: Equatable {
        let openCodeAvailable: Bool
        let pluginInstalled: Bool
        let pluginCurrent: Bool
        let tokenCurrent: Bool

        var registered: Bool {
            openCodeAvailable && pluginInstalled && pluginCurrent && tokenCurrent
        }

        var hasLocalFootprint: Bool {
            pluginInstalled || tokenCurrent
        }
    }

    enum InstallError: LocalizedError {
        case openCodeBinaryNotFound
        case bundledPluginNotFound
        case occupiedPlugin(path: String)

        var errorDescription: String? {
            switch self {
            case .openCodeBinaryNotFound:
                return "OpenCode was not found on this Mac."
            case .bundledPluginNotFound:
                return "The bundled Masko OpenCode plugin is missing from the app."
            case .occupiedPlugin(let path):
                return "Masko did not overwrite the existing non-Masko plugin at \(path)."
            }
        }
    }

    static func status() -> Status {
        Status(
            openCodeAvailable: isOpenCodeAvailable(),
            pluginInstalled: isInstalled(),
            pluginCurrent: isPluginCurrent(),
            tokenCurrent: isTokenWritten()
        )
    }

    static func isOpenCodeAvailable() -> Bool {
        executableURL() != nil
    }

    static func isInstalled() -> Bool {
        guard let text = try? String(contentsOfFile: installedPluginPath, encoding: .utf8) else {
            return false
        }
        return isOwnedPlugin(text)
    }

    static func isPluginCurrent() -> Bool {
        guard let text = try? String(contentsOfFile: installedPluginPath, encoding: .utf8) else {
            return false
        }
        return pluginVersion(in: text) == pluginVersion
            && text.contains("Tested with OpenCode: \(OpenCodeCompatibility.testedVersion)")
    }

    static func isTokenWritten() -> Bool {
        HTTPTokenFile.isCurrent()
    }

    static func isRegistered() -> Bool {
        status().registered
    }

    static func install() throws {
        guard isOpenCodeAvailable() else { throw InstallError.openCodeBinaryNotFound }
        guard let sourceURL = bundledPluginURL(),
              let source = try? Data(contentsOf: sourceURL) else {
            throw InstallError.bundledPluginNotFound
        }

        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: installedPluginPath),
           let existing = try? String(contentsOfFile: installedPluginPath, encoding: .utf8),
           !isOwnedPlugin(existing) {
            throw InstallError.occupiedPlugin(path: installedPluginPath)
        }

        try fileManager.createDirectory(atPath: pluginsDirectory, withIntermediateDirectories: true)
        try source.write(to: URL(fileURLWithPath: installedPluginPath), options: .atomic)
        try writeTokenFile()
        setExplicitlyDisabled(false)
    }

    static func uninstall() throws {
        if let existing = try? String(contentsOfFile: installedPluginPath, encoding: .utf8),
           isOwnedPlugin(existing) {
            try FileManager.default.removeItem(atPath: installedPluginPath)
        }
        setExplicitlyDisabled(true)
    }

    @discardableResult
    static func syncLaunchPlugin() throws -> Bool {
        guard isInstalled() else { return false }
        try install()
        return true
    }

    static var isExplicitlyDisabled: Bool { HookInstaller.disabledFlag(disabledKey) }

    /// Without OpenCode on this Mac the plugin and token cannot be installed
    /// or used, so only the missing CLI is reported.
    static func verify() -> [HookInstaller.Check] {
        let current = status()
        guard current.openCodeAvailable else {
            return [
                HookInstaller.Check(
                    id: "opencode_binary",
                    name: "OpenCode app",
                    status: .warning,
                    message: "OpenCode was not found on this Mac",
                    canAutoFix: false
                ),
            ]
        }
        return [
            HookInstaller.Check(
                id: "opencode_binary",
                name: "OpenCode app",
                status: .ok,
                message: "OpenCode detected",
                canAutoFix: false
            ),
            HookInstaller.Check(
                id: "opencode_plugin",
                name: "OpenCode plugin",
                status: current.pluginCurrent ? .ok : .error,
                message: current.pluginCurrent
                    ? "Masko OpenCode plugin \(pluginVersion) installed"
                    : "Masko OpenCode plugin is missing or outdated",
                canAutoFix: true
            ),
            HookInstaller.Check(
                id: "opencode_token",
                name: "OpenCode key for Masko",
                status: current.tokenCurrent ? .ok : .error,
                message: current.tokenCurrent
                    ? "Up to date"
                    : "Missing or old. Repair renews it.",
                canAutoFix: true
            ),
        ]
    }

    static func executableURL() -> URL? {
        let paths = [
            NSHomeDirectory() + "/.opencode/bin/opencode",
            NSHomeDirectory() + "/.local/bin/opencode",
            "/opt/homebrew/bin/opencode",
            "/usr/local/bin/opencode",
        ]
        if let path = paths.first(where: FileManager.default.isExecutableFile(atPath:)) {
            return URL(fileURLWithPath: path)
        }
        return LocalBinaryResolver.resolve("opencode").map(URL.init(fileURLWithPath:))
    }

    static func isOwnedPlugin(_ text: String) -> Bool {
        text.contains(managedMarker)
    }

    static func pluginVersion(in text: String) -> String? {
        let prefix = "// Plugin version:"
        guard let line = text.components(separatedBy: .newlines).first(where: {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix(prefix)
        }) else { return nil }
        let value = line.trimmingCharacters(in: .whitespaces).dropFirst(prefix.count)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func bundledPluginURL() -> URL? {
        Bundle.module.url(
            forResource: "masko-agent",
            withExtension: "js",
            subdirectory: "OpenCodePlugin"
        )
    }

    /// The token file is shared with hook-sender and the other plugins;
    /// ``HTTPTokenFile`` owns its location and permissions.
    private static func writeTokenFile() throws {
        try HTTPTokenFile.writeCurrent()
    }

    private static func setExplicitlyDisabled(_ disabled: Bool) {
        HookInstaller.setDisabledFlag(disabled, disabledKey)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    private static let disabledKey = "openCodePluginExplicitlyDisabled"
}
