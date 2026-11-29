import Foundation

/// One-shot detector for the versions of AI coding tools installed on
/// the current machine. Used by ``TrafficCapture.logSessionStart()``
/// so every session log carries the exact tool versions that produced
/// its traffic — handy when diagnosing a regression against a specific
/// Claude Code, Codex, Cursor, or Hermes release.
///
/// Fast and best-effort: each probe runs the tool's own `--version`
/// command (or reads an app bundle's Info.plist) with a short timeout.
/// Missing tools are returned as `nil` rather than throwing.
///
/// Runs on the calling thread. The total wall time is bounded by the
/// per-probe timeout; on a machine with all three tools installed the
/// aggregate cost is ~100-200 ms. This is acceptable because the
/// caller (`AppStore.start()`) only invokes it once per launch, from
/// a background task.
enum ToolVersionProbe {

    static let perProbeTimeout: TimeInterval = 2.0

    /// Detect all known AI coding tools. Returns a `[toolName: version]`
    /// map. Tools whose binary is missing or whose probe timed out are
    /// reported as the string `"not-detected"`.
    static func detectAll() -> [String: String] {
        [
            "claude_code": detectClaudeCode(),
            "codex_cli": detectCodexCLI(),
            "codex_desktop": detectCodexDesktop(),
            "kimi_code": detectKimiCode(),
            "grok_build": detectGrokBuild(),
            "opencode": detectOpenCode(),
            "cursor_desktop": detectCursorDesktop(),
            "cursor_cli": detectCursorCLI(),
            "hermes": detectHermes()
        ]
    }

    // MARK: - Per-tool probes

    /// Claude Code CLI: `claude --version` → "2.1.114 (Claude Code)".
    static func detectClaudeCode() -> String { cliVersion("claude") }

    /// Codex CLI: `codex --version`.
    static func detectCodexCLI() -> String { cliVersion("codex") }

    static func detectKimiCode() -> String {
        guard let executable = LocalBinaryResolver.resolve("kimi") else { return "not-detected" }
        if let version = nodePackageVersion(
            executablePath: executable,
            expectedPackageName: "@moonshot-ai/kimi-code"
        ) {
            return version
        }
        if let out = runShort(executablePath: executable, args: ["--version"]) {
            return firstLine(out)
        }
        return "not-detected"
    }

    static func detectGrokBuild() -> String {
        guard let executable = LocalBinaryResolver.resolve(
            "grok",
            explicitPaths: ["\(NSHomeDirectory())/.grok/bin/grok"]
        ) else { return "not-detected" }
        guard let out = runShort(executablePath: executable, args: ["--version"]) else {
            return "not-detected"
        }
        let line = firstLine(out)
        let fields = line.split(whereSeparator: \.isWhitespace)
        if fields.count >= 2, fields[0].lowercased() == "grok" {
            return String(fields[1])
        }
        return line
    }

    static func detectOpenCode() -> String {
        guard let executable = OpenCodePluginInstaller.executableURL() else { return "not-detected" }
        guard let output = runShort(executablePath: executable.path, args: ["--version"]) else {
            return "not-detected"
        }
        let line = firstLine(output)
        let fields = line.split(whereSeparator: \.isWhitespace)
        if fields.count >= 2, fields[0].lowercased() == "opencode" {
            return String(fields[1])
        }
        return line
    }

    /// Codex Desktop: reads the Info.plist from `/Applications/Codex.app`
    /// (the location it ships to). Returns "not-installed" if the app
    /// isn't present.
    static func detectCodexDesktop() -> String {
        detectAppBundleVersion(paths: [
            "/Applications/Codex.app/Contents/Info.plist",
            "/Applications/OpenAI Codex.app/Contents/Info.plist"
        ])
    }

    static func detectCursorDesktop() -> String {
        detectAppBundleVersion(paths: [
            "/Applications/Cursor.app/Contents/Info.plist"
        ])
    }

    static func detectCursorCLI() -> String {
        if let out = runShort(command: "cursor", args: ["--version"]) {
            return firstLine(out)
        }
        if let out = runShort(
            executablePath: "/Applications/Cursor.app/Contents/Resources/app/bin/cursor",
            args: ["--version"]
        ) {
            return firstLine(out)
        }
        return "not-detected"
    }

    static func detectHermes() -> String { cliVersion("hermes") }

    /// First line of `<name> --version`, or "not-detected".
    private static func cliVersion(_ name: String) -> String {
        runShort(command: name, args: ["--version"]).map(firstLine) ?? "not-detected"
    }

    // MARK: - Shell invocation

    /// Run `command <args>` with a short timeout. Returns trimmed
    /// stdout on success or nil on failure / timeout / missing binary.
    ///
    /// Looks the binary up via the user's `$PATH` augmented with the
    /// common install locations Claude Code / gh / codex ship to.
    private static func runShort(command: String, args: [String]) -> String? {
        guard let exec = LocalBinaryResolver.resolve(command) else { return nil }
        return runShort(executablePath: exec, args: args)
    }

    private static func runShort(executablePath: String, args: [String]) -> String? {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = args

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try process.run()
        } catch {
            return nil
        }

        let deadline = Date().addingTimeInterval(perProbeTimeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning {
            process.terminate()
            return nil
        }

        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Resolve npm-linked CLIs without starting their JavaScript runtime. Kimi
    /// commonly lives at `bin/kimi -> .../kimi-code/dist/main.mjs`, and its
    /// package metadata is both faster and less likely to exceed health-probe
    /// deadlines than invoking the CLI during app startup.
    private static func nodePackageVersion(
        executablePath: String,
        expectedPackageName: String
    ) -> String? {
        var directory = URL(fileURLWithPath: executablePath)
            .resolvingSymlinksInPath()
            .deletingLastPathComponent()

        for _ in 0..<4 {
            let packageURL = directory.appendingPathComponent("package.json")
            if let data = try? Data(contentsOf: packageURL),
               let package = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               package["name"] as? String == expectedPackageName,
               let version = package["version"] as? String,
               !version.isEmpty {
                return version
            }
            directory.deleteLastPathComponent()
        }
        return nil
    }

    private static func detectAppBundleVersion(paths: [String]) -> String {
        for path in paths {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let plist = try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil
                  ) as? [String: Any] else { continue }
            let short = plist["CFBundleShortVersionString"] as? String ?? "?"
            let build = plist["CFBundleVersion"] as? String ?? "?"
            return "\(short) (\(build))"
        }
        return "not-installed"
    }

    private static func firstLine(_ text: String) -> String {
        text.split(separator: "\n").first.map(String.init) ?? text
    }
}

enum AgentIntegrationCompatibility {
    static let claudeCodeTestedVersion = "2.1.227"
    static let codexTestedVersion = "0.147.0"
    static let cursorTestedVersion = "3.16.17"
    static let hermesTestedVersion = "0.17.0"

    static func requiresReview(installedVersion: String, testedVersion: String) -> Bool {
        let installed = installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !installed.isEmpty,
              installed != "not-detected",
              installed != "not-installed" else { return false }
        let versionTokens = installed.split { character in
            !character.isNumber && character != "."
        }.map(String.init)
        return !versionTokens.contains(testedVersion)
    }
}
