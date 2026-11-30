import Foundation

/// Installs Masko's global Grok Build hooks and enables the shared leader.
///
/// Global hook files are always trusted by Grok. The leader lets Masko attach
/// as a second ACP client so questions and permissions can be answered from
/// the overlay while the terminal remains the primary session driver.
enum GrokHookInstaller {
    static let events = [
        "SessionStart",
        "UserPromptSubmit",
        "PreToolUse",
        "PostToolUse",
        "PostToolUseFailure",
        "PermissionDenied",
        "Stop",
        "StopFailure",
        "StopCancelled",
        "Notification",
        "SubagentStart",
        "SubagentStop",
        "PreCompact",
        "PostCompact",
        "SessionEnd",
    ]

    static var grokHome: URL {
        let environment = ProcessInfo.processInfo.environment
        let configured = environment["GROK_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = configured.flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.grok"
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static var hooksPath: String {
        grokHome
            .appendingPathComponent("hooks", isDirectory: true)
            .appendingPathComponent("masko-agent.json")
            .path
    }

    static var configPath: String {
        grokHome.appendingPathComponent("config.toml").path
    }

    enum InstallError: Error, LocalizedError {
        case occupiedHookPath(String)
        case configUnreadable(String)
        case leaderExplicitlyDisabled(String)

        var errorDescription: String? {
            switch self {
            case let .occupiedHookPath(path):
                return "Masko found a non-Masko hook at \(path) and left it unchanged."
            case let .configUnreadable(path):
                return "Masko could not read \(path) and left it unchanged."
            case let .leaderExplicitlyDisabled(path):
                return "Grok leader mode is explicitly disabled in \(path). Enable use_leader to answer from Masko."
            }
        }
    }

    static func isRegistered() -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: hooksPath)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else {
            return false
        }
        return events.allSatisfy { event in
            guard let groups = hooks[event] as? [[String: Any]] else { return false }
            return groups.contains { group in
                guard let handlers = group["hooks"] as? [[String: Any]] else { return false }
                return handlers.contains { handler in
                    guard let command = handler["command"] as? String else { return false }
                    return isOwned(command)
                }
            }
        }
    }

    static func isLeaderEnabled() -> Bool {
        guard let text = try? String(contentsOfFile: configPath, encoding: .utf8) else {
            return false
        }
        return leaderSetting(in: text) == true
    }

    static func verify() -> HookInstaller.Check {
        let hooksReady = isRegistered()
        let leaderReady = isLeaderEnabled()
        return HookInstaller.Check(
            id: "hooks_registered_grok-build",
            name: "Grok Build connection",
            status: hooksReady && leaderReady ? .ok : .error,
            message: hooksReady && leaderReady
                ? "Connected, and answers from Masko are on"
                : "Not fully connected. Repair connects it.",
            canAutoFix: true
        )
    }

    /// True when the hook file is one Masko Agent wrote, in this version or
    /// an older one with other events: every hook in it runs our command.
    /// `isRegistered` asks for every current event, so it cannot tell an
    /// older install of ours from another tool's file (invariant I18).
    static func ownsHookFile() -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: hooksPath)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any], !hooks.isEmpty else {
            return false
        }
        return hooks.values.allSatisfy { value in
            guard let groups = value as? [[String: Any]], !groups.isEmpty else { return false }
            return groups.allSatisfy { group in
                guard let handlers = group["hooks"] as? [[String: Any]], !handlers.isEmpty else { return false }
                return handlers.allSatisfy { ($0["command"] as? String).map(isOwned) ?? false }
            }
        }
    }

    static func install() throws {
        try HookInstaller.ensureBinaryExists()
        let hookURL = URL(fileURLWithPath: hooksPath)
        if FileManager.default.fileExists(atPath: hooksPath), !ownsHookFile() {
            throw InstallError.occupiedHookPath(hooksPath)
        }
        try FileManager.default.createDirectory(
            at: hookURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try managedHookData().write(to: hookURL, options: .atomic)
        try enableLeaderMode()
        setExplicitlyDisabled(false)
    }

    static func uninstall() throws {
        if ownsHookFile() {
            try FileManager.default.removeItem(atPath: hooksPath)
        }
        try disableLeaderMode()
        setExplicitlyDisabled(true)
    }

    @discardableResult
    static func syncLaunchHooks() throws -> Bool {
        // An older install of ours is refreshed to the current events.
        guard ownsHookFile() else { return false }
        try install()
        return true
    }

    static var isExplicitlyDisabled: Bool { HookInstaller.disabledFlag(disabledKey) }

    static var commandString: String { HookInstaller.command(source: "grok-build") }

    static func leaderSetting(in text: String) -> Bool? {
        // `cli.use_leader = ...` before the first table sets the same key.
        for line in rootLines(in: text) {
            if line.code == "cli.use_leader=true" { return true }
            if line.code == "cli.use_leader=false" { return false }
        }
        guard let body = tableBody(named: "cli", in: text) else { return nil }
        for line in body.split(whereSeparator: \.isNewline) {
            let code = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard code.hasPrefix("use_leader") else { continue }
            let parts = code.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard parts.count == 2, parts[0] == "use_leader" else { continue }
            if parts[1] == "true" { return true }
            if parts[1] == "false" { return false }
        }
        return nil
    }

    static func enablingLeaderMode(in text: String) throws -> String {
        if leaderSetting(in: text) == true { return text }
        if leaderSetting(in: text) == false {
            throw InstallError.leaderExplicitlyDisabled(configPath)
        }

        if let headerRange = tableHeaderRange(named: "cli", in: text) {
            return inserting("use_leader = true", after: headerRange, in: text)
        }
        // A config that sets cli through dotted keys already defines the
        // table, so a `[cli]` header would be a second one, which TOML
        // rejects (invariant I18). The setting joins those keys.
        if let dotted = rootLines(in: text).last(where: { $0.code.hasPrefix("cli.") && $0.code.contains("=") }) {
            return inserting("cli.use_leader = true", after: dotted.full, in: text)
        }

        var result = text
        // Always exactly one line end before our table, so uninstall can take
        // exactly that one back. The marker goes above the header: it tells
        // uninstall that the table is ours too.
        if !result.isEmpty { result += "\n" }
        result += "\(leaderMarker)\n[cli]\nuse_leader = true\n"
        return result
    }

    /// The comment above every leader setting this app writes. Masko for
    /// Mac writes "# Masko Desktop enables direct overlay answers.".
    static let leaderMarker = "# Masko Agent enables direct overlay answers."

    /// Our marker and `setting` on their own lines after `line`. When `line`
    /// is the last one, with no line end, ours gets none either, so
    /// uninstall knows to take back the line end before the marker.
    private static func inserting(_ setting: String, after line: Range<String.Index>, in text: String) -> String {
        var result = text
        let endsLine = text[text.index(before: line.upperBound)].isNewline
        let lines = "\(leaderMarker)\n\(setting)"
        result.insert(contentsOf: endsLine ? lines + "\n" : "\n" + lines, at: line.upperBound)
        return result
    }

    /// `config.toml` without the leader lines `enablingLeaderMode` added,
    /// and without the `[cli]` table when it added that and it holds nothing
    /// else (invariant I18). Masko for Mac's setting is not ours and stays.
    static func removingLeaderMode(from text: String) -> String {
        let lines = tomlLines(in: text)
        guard let index = lines.firstIndex(where: { text[$0.content].trimmingCharacters(in: .whitespaces) == leaderMarker }) else {
            return text
        }
        let marker = lines[index]
        var removed: [Range<String.Index>] = []
        if index + 2 < lines.count, lines[index + 1].code == "[cli]", lines[index + 2].code == "use_leader=true" {
            let setting = lines[index + 2]
            let next = lines[(index + 3)...].first { !$0.code.isEmpty }
            if next == nil || next?.code.hasPrefix("[") == true {
                var range = marker.full.lowerBound..<setting.full.upperBound
                // The line end install put before the table goes too, when
                // that glues no two lines together.
                let before = text[..<range.lowerBound]
                if before.last?.isNewline == true,
                   range.upperBound == text.endIndex || before.dropLast().isEmpty || before.dropLast().last?.isNewline == true {
                    range = text.index(before: range.lowerBound)..<range.upperBound
                }
                removed = [range]
            } else {
                // Someone added keys under our table: the header stays.
                removed = [marker.full, setting.full]
            }
        } else if index + 1 < lines.count, ["use_leader=true", "cli.use_leader=true"].contains(lines[index + 1].code) {
            let setting = lines[index + 1]
            var range = marker.full.lowerBound..<setting.full.upperBound
            // Inserted after a last line with no line end: that line ends
            // without one again.
            if setting.full.upperBound == setting.content.upperBound, range.lowerBound > text.startIndex {
                range = text.index(before: range.lowerBound)..<range.upperBound
            }
            removed = [range]
        }
        var result = text
        for range in removed.reversed() {
            result.removeSubrange(range)
        }
        return result
    }

    private struct TOMLLine {
        /// The line without its line end.
        let content: Range<String.Index>
        /// The line with its line end.
        let full: Range<String.Index>
        /// The code before any comment, without spaces or tabs.
        let code: String
    }

    private static func tomlLines(in text: String) -> [TOMLLine] {
        var lines: [TOMLLine] = []
        var cursor = text.startIndex
        while cursor < text.endIndex {
            let lineEnd = text[cursor...].firstIndex(where: \.isNewline) ?? text.endIndex
            let next = lineEnd < text.endIndex ? text.index(after: lineEnd) : text.endIndex
            let code = text[cursor..<lineEnd]
                .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .filter { $0 != " " && $0 != "\t" }
            lines.append(TOMLLine(content: cursor..<lineEnd, full: cursor..<next, code: String(code)))
            cursor = next
        }
        return lines
    }

    /// The lines before the first table header: the root table's keys.
    private static func rootLines(in text: String) -> [TOMLLine] {
        Array(tomlLines(in: text).prefix { !$0.code.hasPrefix("[") })
    }

    private static func disableLeaderMode() throws {
        guard FileManager.default.fileExists(atPath: configPath) else { return }
        let existing: String
        do {
            existing = try String(contentsOf: URL(fileURLWithPath: configPath), encoding: .utf8)
        } catch {
            throw InstallError.configUnreadable(configPath)
        }
        let updated = removingLeaderMode(from: existing)
        guard updated != existing else { return }
        try HookInstaller.writeIfChanged(Data(updated.utf8), toPath: configPath)
    }

    private static func managedHookData() throws -> Data {
        let groups: [String: Any] = Dictionary(uniqueKeysWithValues: events.map { event in
            (
                event,
                [["hooks": [[
                    "type": "command",
                    "command": commandString,
                    "timeout": 5,
                ]]]]
            )
        })
        return try JSONSerialization.data(
            withJSONObject: ["hooks": groups],
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    private static func enableLeaderMode() throws {
        let url = URL(fileURLWithPath: configPath)
        let existing: String
        if FileManager.default.fileExists(atPath: configPath) {
            do {
                existing = try String(contentsOf: url, encoding: .utf8)
            } catch {
                throw InstallError.configUnreadable(configPath)
            }
        } else {
            existing = ""
        }
        let updated = try enablingLeaderMode(in: existing)
        guard updated != existing else { return }
        try HookInstaller.writeIfChanged(Data(updated.utf8), toPath: configPath)
    }

    private static func tableHeaderRange(named name: String, in text: String) -> Range<String.Index>? {
        var cursor = text.startIndex
        while cursor < text.endIndex {
            let lineEnd = text[cursor...].firstIndex(where: \.isNewline) ?? text.endIndex
            let line = text[cursor..<lineEnd]
                .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // `[ cli ]` is the same table: a second `[cli]` would make the
            // file invalid TOML (invariant I18).
            let compact = line.filter { $0 != " " && $0 != "\t" }
            if compact == "[\(name)]" {
                let end = lineEnd < text.endIndex ? text.index(after: lineEnd) : lineEnd
                return cursor..<end
            }
            cursor = lineEnd < text.endIndex ? text.index(after: lineEnd) : text.endIndex
        }
        return nil
    }

    private static func tableBody(named name: String, in text: String) -> String? {
        guard let header = tableHeaderRange(named: name, in: text) else { return nil }
        var end = text.endIndex
        var cursor = header.upperBound
        while cursor < text.endIndex {
            let lineEnd = text[cursor...].firstIndex(where: \.isNewline) ?? text.endIndex
            let line = text[cursor..<lineEnd]
                .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                end = cursor
                break
            }
            cursor = lineEnd < text.endIndex ? text.index(after: lineEnd) : text.endIndex
        }
        return String(text[header.upperBound..<end])
    }

    private static func isOwned(_ command: String) -> Bool {
        command == commandString || (
            HookInstaller.isCurrentCommand(command)
                && command.contains("--source")
                && command.contains("grok-build")
        )
    }

    private static let disabledKey = "integration.grok-build.hooksDisabled"

    private static func setExplicitlyDisabled(_ disabled: Bool) {
        HookInstaller.setDisabledFlag(disabled, disabledKey)
    }
}
