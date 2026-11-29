import AppKit
import Foundation

/// Shared utility for focusing the terminal running a Claude Code session.
/// Attempts IDE extension URI first (exact tab), falls back to AppleScript app activation.
enum IDETerminalFocus {
    static let cursorBundleId = "com.todesktop.230313mzl4w4u92"
    static let claudeDesktopBundleId = "com.anthropic.claudefordesktop"

    /// Focus the terminal for a given session. Returns immediately; the whole
    /// resolution + focus runs on `focusQueue`. The Codex process-tree walk
    /// (a loop of blocking `ps` subprocesses) must hop queues here too - it
    /// froze the UI and starved the global event tap when it ran on main.
    static func focusSession(_ session: AgentSession) {
        // A conversation in the Claude desktop app opens itself by link.
        if let host = session.hostSessionId,
           let link = ClaudeDesktopSession.link(hostSessionId: host) {
            DispatchQueue.main.async { NSWorkspace.shared.open(link) }
            return
        }
        let projectDir = session.projectDir
        let savedBundleId = session.terminalBundleId ?? fallbackBundleId(for: session.agentSource)
        let sessionTerminalPid = session.terminalPid
        let sessionShellPid = session.shellPid
        let needsCodexResolution = session.agentSource == .codex && sessionTerminalPid == nil

        focusQueue.async {
            var terminalPid = sessionTerminalPid
            var shellPid = sessionShellPid
            if needsCodexResolution,
               let resolved = CodexInteractiveBridge.resolveTerminalContext(projectDir: projectDir) {
                terminalPid = resolved.terminalPid
                shellPid = resolved.shellPid
            }

            performFocus(
                terminalPid: terminalPid,
                shellPid: shellPid,
                projectDir: projectDir,
                savedBundleId: savedBundleId
            )
        }
    }

    static func fallbackBundleId(for source: AgentSource) -> String? {
        switch source {
        case .cursor:
            return cursorBundleId
        default:
            return nil
        }
    }

    /// Bundle IDs of terminal apps. For these, `open -b <bundle> <folder>`
    /// must NEVER be used to "focus" the session — that command opens a NEW
    /// window/tab at the folder instead of raising the existing one. The
    /// folder-open idiom is only correct for document-based IDEs.
    private static let terminalBundleIds: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.github.wez.wezterm",
        "net.kovidgoyal.kitty",
        "com.mitchellh.ghostty",
        "org.alacritty",
        "dev.warp.Warp-Stable",
    ]

    private static func isTerminalApp(_ bundleId: String) -> Bool {
        terminalBundleIds.contains(bundleId)
    }

    /// Serial background queue for the focus work. All of the heavy lifting
    /// here — `open -b`, `osascript`, and AppleScript to System Events — is
    /// synchronous and can block for seconds (Accessibility prompts, a slow
    /// target app). Running it on the main thread froze the UI AND starved
    /// the global keyboard event tap (which lives on the main run loop),
    /// making the whole machine's input feel broken. Keep it off main.
    private static let focusQueue = DispatchQueue(
        label: "com.masko.agent.terminal-focus",
        qos: .userInitiated
    )

    /// Focus the terminal/IDE running a session, raising the correct window
    /// (across Spaces where possible). Returns immediately; the actual work
    /// runs on `focusQueue` so it can never block the main thread.
    ///
    /// Terminals and IDEs are handled differently on purpose:
    /// - **Terminals**: never open the folder (it spawns a new window). Switch
    ///   to the exact tab ONLY where we can match it reliably by tty
    ///   (iTerm2 / Terminal.app); otherwise just raise the right window, then
    ///   fall back to activating the app.
    /// - **IDEs** (VS Code, Cursor, JetBrains, Zed, …): opening the workspace
    ///   folder correctly raises that window and crosses Spaces.
    static func focus(terminalPid: Int? = nil, shellPid: Int? = nil, projectDir: String? = nil, savedBundleId: String? = nil) {
        focusQueue.async {
            performFocus(terminalPid: terminalPid, shellPid: shellPid, projectDir: projectDir, savedBundleId: savedBundleId)
        }
    }

    private static func performFocus(terminalPid: Int? = nil, shellPid: Int? = nil, projectDir: String? = nil, savedBundleId: String? = nil) {
        // Resolve bundle ID from terminalPid, fall back to persisted bundleId
        var bundleId: String?
        if let pid = terminalPid,
           let app = NSRunningApplication(processIdentifier: pid_t(pid)) {
            bundleId = app.bundleIdentifier
        }
        if bundleId == nil {
            bundleId = savedBundleId
        }

        // Claude Desktop: activate the app window
        if bundleId == claudeDesktopBundleId {
            activateApp(bundleId: claudeDesktopBundleId)
            return
        }

        // === Terminal apps ===
        // Never open the folder. Prefer, in order: exact tab (only for
        // terminals we can match reliably), then raise the right window
        // (crosses Spaces), then activate the app.
        if let bundleId, isTerminalApp(bundleId) {
            // 1. Exact tab — only iTerm2 / Terminal.app, matched by tty (100% reliable).
            if let shellPid, activateTerminalTab(bundleId: bundleId, shellPid: shellPid) {
                return
            }
            // 2. Raise the right window by title (AXRaise — works across Spaces).
            if let projectDir, let pid = terminalPid,
               let app = NSRunningApplication(processIdentifier: pid_t(pid)),
               let processName = app.localizedName {
                let folderName = (projectDir as NSString).lastPathComponent
                if raiseWindowByTitle(processName: processName, titleContains: folderName) {
                    return
                }
            }
            // 3. Activate the specific process (right window with multiple instances).
            if let pid = terminalPid,
               let app = NSRunningApplication(processIdentifier: pid_t(pid)),
               app.activate() {
                return
            }
            // 4. Activate the app by bundle id.
            activateApp(bundleId: bundleId)
            return
        }

        // === Document-based IDEs ===
        if let bundleId {
            // Exact terminal-tab focus via the IDE extension, when enabled.
            if let shellPid, UserDefaults.app.bool(forKey: "ideExtensionEnabled") {
                // Bring the correct workspace window to front (handles multi-window IDEs like Cursor)
                if let projectDir {
                    bringWindowToFront(bundleId: bundleId, projectDir: projectDir)
                } else if let pid = terminalPid,
                   let app = NSRunningApplication(processIdentifier: pid_t(pid)) {
                    app.activate()
                }

                // JetBrains: activate via AppleScript (works across fullscreen/Spaces),
                // then HTTP request to built-in server for terminal tab focus
                if ExtensionInstaller.isJetBrainsIDE(bundleId: bundleId) {
                    activateApp(bundleId: bundleId)
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.3) {
                        let url = URL(string: "http://localhost:63342/api/masko/focus?pid=\(shellPid)")!
                        var request = URLRequest(url: url, timeoutInterval: 1)
                        request.httpMethod = "GET"
                        URLSession.shared.dataTask(with: request).resume()
                    }
                    return
                }

                // VS Code family: URI scheme to extension
                if let scheme = ExtensionInstaller.uriScheme(forBundleId: bundleId) {
                    let urlString = "\(scheme)://masko.masko-terminal-focus/focus?pid=\(shellPid)"
                    if let url = URL(string: urlString) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            NSWorkspace.shared.open(url)
                        }
                        return
                    }
                }
            }

            // Raise the correct workspace window by opening its folder.
            if let projectDir {
                bringWindowToFront(bundleId: bundleId, projectDir: projectDir)
                return
            }
        }

        // === Fallbacks (no bundle id, or no project dir) ===
        // Try to raise the specific window by title (handles multiple fullscreen windows)
        if let projectDir, let pid = terminalPid,
           let app = NSRunningApplication(processIdentifier: pid_t(pid)),
           let processName = app.localizedName {
            let folderName = (projectDir as NSString).lastPathComponent
            if raiseWindowByTitle(processName: processName, titleContains: folderName) {
                return
            }
        }

        // Activate the SPECIFIC process by PID (correct window with multiple instances)
        if let pid = terminalPid,
           let app = NSRunningApplication(processIdentifier: pid_t(pid)),
           app.activate() {
            return
        }

        // Fallback: bring IDE/terminal to foreground by bundle ID (no specific PID)
        if let bundleId {
            activateApp(bundleId: bundleId)
            return
        }
        // Last resort: find any running terminal app
        let bundleIDs = [
            "com.apple.Terminal",
            "com.googlecode.iterm2",
            "com.github.wez.wezterm",
            "net.kovidgoyal.kitty",
            cursorBundleId,
            "com.microsoft.VSCode",
            "com.microsoft.VSCodeInsiders",
            "com.exafunction.windsurf",
            "dev.zed.Zed",
            "com.mitchellh.ghostty",
            "org.alacritty",
            "dev.warp.Warp-Stable",
            "com.google.antigravity",
            "com.jetbrains.pycharm",
            "com.jetbrains.pycharm.ce",
            "com.jetbrains.intellij",
            "com.jetbrains.intellij.ce",
            "com.jetbrains.WebStorm",
            "com.jetbrains.goland",
            "com.jetbrains.CLion",
            "com.jetbrains.PhpStorm",
            "com.jetbrains.rubymine",
            "com.jetbrains.rider",
            "com.anthropic.claudefordesktop",
            "com.openai.codex",
        ]
        for id in bundleIDs {
            if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == id }) {
                activateApp(bundleId: id)
                return
            }
        }
    }

    /// Get the tty name for a given PID (e.g. "ttys003").
    private static func ttyForPid(_ pid: Int) -> String? {
        Subprocess.output("/bin/ps", ["-o", "tty=", "-p", "\(pid)"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Try to switch to the exact terminal tab matching shellPid's tty.
    /// Returns true if a terminal-specific AppleScript succeeded.
    private static func activateTerminalTab(bundleId: String, shellPid: Int) -> Bool {
        guard let tty = ttyForPid(shellPid), !tty.isEmpty else { return false }
        let ttyDevice = "/dev/\(tty)"

        let script: String?
        switch bundleId {
        case "com.googlecode.iterm2":
            script = """
            tell application "iTerm2"
                activate
                repeat with aWindow in windows
                    repeat with aTab in tabs of aWindow
                        repeat with aSession in sessions of aTab
                            if tty of aSession is \(AppleScriptText.literal(ttyDevice)) then
                                select aTab
                                return
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
            """
        case "com.apple.Terminal":
            script = """
            tell application "Terminal"
                activate
                repeat with aWindow in windows
                    repeat with aTab in tabs of aWindow
                        if tty of aTab is \(AppleScriptText.literal(ttyDevice)) then
                            set selected tab of aWindow to aTab
                            set index of aWindow to 1
                            return
                        end if
                    end repeat
                end repeat
            end tell
            """
        default:
            script = nil
        }

        guard let src = script else { return false }
        // Try in-process first (works in .app bundle with NSAppleEventsUsageDescription)
        if let appleScript = NSAppleScript(source: src) {
            var error: NSDictionary?
            appleScript.executeAndReturnError(&error)
            if let error {
                let code = error[NSAppleScript.errorNumber] as? Int ?? 0
                // -1743 = not authorized — try osascript subprocess as fallback
                if code == -1743 {
                    return runOsascript(src)
                }
                return false
            }
            return true
        }
        return false
    }

    /// Run AppleScript via osascript subprocess (inherits caller's Automation permissions).
    private static func runOsascript(_ source: String) -> Bool {
        Subprocess.output("/usr/bin/osascript", ["-e", source]) != nil
    }

    /// Bring the correct IDE window to front by opening its workspace path.
    /// `open -b <bundleId> <projectDir>` tells macOS to activate the window for that workspace.
    /// `projectDir` comes from a hook payload: only an absolute path to an
    /// existing folder is passed on, so a value like `-a` can not become an
    /// option of `open`.
    private static func bringWindowToFront(bundleId: String, projectDir: String) {
        guard isExistingFolder(projectDir) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-b", bundleId, projectDir]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    static func isExistingFolder(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Raise a specific window by matching its title. Uses Accessibility API via AppleScript
    /// which works across fullscreen Spaces. Returns true if a matching window was found and raised.
    @discardableResult
    private static func raiseWindowByTitle(processName: String, titleContains: String) -> Bool {
        let src = """
        tell application "System Events"
            set targetProcess to first process whose name is \(AppleScriptText.literal(processName))
            repeat with aWindow in windows of targetProcess
                if name of aWindow contains \(AppleScriptText.literal(titleContains)) then
                    perform action "AXRaise" of aWindow
                    set frontmost of targetProcess to true
                    return true
                end if
            end repeat
        end tell
        return false
        """
        if let script = NSAppleScript(source: src) {
            var error: NSDictionary?
            let result = script.executeAndReturnError(&error)
            if error == nil {
                return result.booleanValue
            }
            // Try osascript fallback
            return runOsascript(src)
        }
        return false
    }

    /// AppleScript `tell application id` — most reliable cross-Space activation
    /// on macOS 14+. Runs via the `osascript` subprocess (background-safe)
    /// since `focus()` now executes off the main thread.
    private static func activateApp(bundleId: String) {
        _ = runOsascript("tell application id \(AppleScriptText.literal(bundleId)) to activate")
    }
}

/// Builds AppleScript source safely from data.
///
/// Window titles come from project folder names, and folder names can
/// hold any character. Escaping only `"` let a name like `a\" & (do shell
/// script ...) --` close the string early and run a shell command inside
/// `tell application "System Events"`.
enum AppleScriptText {
    /// A quoted AppleScript string literal for `value`. Backslashes are
    /// escaped before quotes, which are the only two characters that end or
    /// alter a literal.
    static func literal(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + escaped + "\""
    }
}
