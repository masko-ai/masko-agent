import Foundation

/// Installs Masko-owned Kimi Code hooks without reserializing the user's TOML.
///
/// Kimi stores hooks as `[[hooks]]` array tables. This installer preserves all
/// unrelated bytes, removes only tables whose command is Masko Agent's Kimi
/// command, and appends a canonical managed block for every supported event.
/// Masko for Mac's tables (its own hook-sender, its own marker comment) are
/// unrelated bytes here, so both apps can be connected to Kimi at once.
enum KimiHookInstaller {
    static let events = [
        "SessionStart",
        "TurnStarted",
        "UserPromptSubmit",
        "PreToolUse",
        "PermissionRequest",
        "PermissionResult",
        "PostToolUse",
        "PostToolUseFailure",
        "PreCompact",
        "PostCompact",
        "Stop",
        "StopFailure",
        "Interrupt",
        "SessionEnd",
        "SubagentStart",
        "SubagentStop",
        "Notification",
        "SessionHeartbeat",
    ]

    static var settingsPath: String {
        let environment = ProcessInfo.processInfo.environment
        let root = environment["KIMI_CODE_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = root.flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.kimi-code"
        return URL(fileURLWithPath: base).appendingPathComponent("config.toml").path
    }

    enum InstallError: Error, LocalizedError {
        case settingsUnreadable(path: String)
        case ambiguousManagedBlock(path: String)

        var errorDescription: String? {
            switch self {
            case let .settingsUnreadable(path):
                return "Could not read \(path). Masko left the Kimi Code configuration unchanged."
            case let .ambiguousManagedBlock(path):
                return "Found an ambiguous Masko hook in \(path). Masko left the Kimi Code configuration unchanged."
            }
        }
    }

    static func isRegistered() -> Bool {
        guard let text = try? String(contentsOfFile: settingsPath, encoding: .utf8),
              let installed = try? managedEvents(in: text, managedCommand: commandString) else {
            return false
        }
        return Set(events).isSubset(of: installed)
    }

    static func verify() -> HookInstaller.Check {
        let registered = isRegistered()
        return HookInstaller.Check(
            id: "hooks_registered_kimi-code",
            name: "Kimi Code connection",
            status: registered ? .ok : .error,
            message: registered
                ? "Connected, all \(events.count) events"
                : "Not connected: nothing for Masko in \(settingsPath). Repair connects it.",
            canAutoFix: true
        )
    }

    static func install() throws {
        try HookInstaller.ensureBinaryExists()
        let path = settingsPath
        let existing = try read(path: path)
        let updated = try installingManagedHooks(in: existing, managedCommand: commandString)
        try write(updated, path: path)
        setExplicitlyDisabled(false)
    }

    static func uninstall() throws {
        let path = settingsPath
        guard FileManager.default.fileExists(atPath: path) else {
            setExplicitlyDisabled(true)
            return
        }
        let existing = try read(path: path)
        let updated = try removingManagedHooks(from: existing, managedCommand: commandString)
        try write(updated, path: path)
        setExplicitlyDisabled(true)
    }

    /// Refresh a user-enabled installation after a Masko update.
    @discardableResult
    static func syncLaunchHooks() throws -> Bool {
        guard isRegistered() else { return false }
        try install()
        return true
    }

    static var isExplicitlyDisabled: Bool { HookInstaller.disabledFlag(disabledKey) }

    static var commandString: String { HookInstaller.command(source: "kimi-code") }

    // MARK: - Text transforms

    static func installingManagedHooks(in text: String, managedCommand: String) throws -> String {
        var result = try removingManagedHooks(from: text, managedCommand: managedCommand)
        // Always exactly one line end before our tables, whatever the text
        // ends with, so removal can take exactly that one back and every
        // text comes back byte for byte (invariant I17).
        if !result.isEmpty {
            result += "\n"
        }
        result += events.map { event in
            """
            [[hooks]]
            # \(managedComment)
            event = \(tomlString(event))
            command = \(tomlString(managedCommand))
            timeout = 5
            """
        }.joined(separator: "\n\n")
        result += "\n"
        return result
    }

    static func removingManagedHooks(from text: String, managedCommand: String) throws -> String {
        let blocks = tableBlocks(in: text)
        var ranges: [Range<String.Index>] = []

        for block in blocks where block.name == "[[hooks]]" {
            let body = String(text[block.range])
            let command = value(named: "command", in: body)
            if let command, isOwned(command: command, managedCommand: managedCommand) {
                ranges.append(ownedRange(of: block.range, in: text))
                continue
            }
            if command == nil && looksMaskoManaged(body) {
                throw InstallError.ambiguousManagedBlock(path: settingsPath)
            }
        }

        // The line end install put before its tables goes with the last run
        // of our tables, when that leaves no two lines glued together: the
        // run reaches the end, or the line end made a blank line.
        if var last = ranges.popLast() {
            while let previous = ranges.last, previous.upperBound == last.lowerBound {
                last = ranges.removeLast().lowerBound..<last.upperBound
            }
            let before = text[..<last.lowerBound]
            if before.last?.isNewline == true,
               last.upperBound == text.endIndex || before.dropLast().isEmpty || before.dropLast().last?.isNewline == true {
                last = text.index(before: last.lowerBound)..<last.upperBound
            }
            ranges.append(last)
        }

        var result = text
        for range in ranges.reversed() {
            result.removeSubrange(range)
        }
        return result
    }

    /// One of our tables runs from its header to the next header, except
    /// for comment lines just before that header (and the blank lines
    /// before those): they belong to what follows (invariant I17).
    private static func ownedRange(of range: Range<String.Index>, in text: String) -> Range<String.Index> {
        var contentEnd = range.lowerBound
        var hasTrailingComment = false
        var cursor = range.lowerBound
        while cursor < range.upperBound {
            let lineEnd = text[cursor..<range.upperBound].firstIndex(where: \.isNewline) ?? range.upperBound
            let next = lineEnd < range.upperBound ? text.index(after: lineEnd) : range.upperBound
            let code = text[cursor..<lineEnd].trimmingCharacters(in: .whitespaces)
            if code.hasPrefix("#") && cursor != range.lowerBound {
                hasTrailingComment = true
            } else if !code.isEmpty {
                contentEnd = next
                hasTrailingComment = false
            }
            cursor = next
        }
        return range.lowerBound..<(hasTrailingComment ? contentEnd : range.upperBound)
    }

    static func managedEvents(in text: String, managedCommand: String) throws -> Set<String> {
        var installed: Set<String> = []
        for block in tableBlocks(in: text) where block.name == "[[hooks]]" {
            let body = String(text[block.range])
            let command = value(named: "command", in: body)
            if let command, isOwned(command: command, managedCommand: managedCommand) {
                if let event = value(named: "event", in: body) {
                    installed.insert(event)
                }
            } else if command == nil && looksMaskoManaged(body) {
                throw InstallError.ambiguousManagedBlock(path: settingsPath)
            }
        }
        return installed
    }

    private struct TableBlock {
        let name: String
        let range: Range<String.Index>
    }

    private static func tableBlocks(in text: String) -> [TableBlock] {
        var headers: [(name: String, start: String.Index)] = []
        var cursor = text.startIndex
        while cursor < text.endIndex {
            // Any line end: "\r\n" is one Character and never equals "\n"
            // (invariant I17).
            let lineEnd = text[cursor...].firstIndex(where: \.isNewline) ?? text.endIndex
            let line = text[cursor..<lineEnd]
            let withoutComment = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if withoutComment.hasPrefix("[") && withoutComment.hasSuffix("]") {
                let compact = withoutComment.replacingOccurrences(of: " ", with: "")
                    .replacingOccurrences(of: "\t", with: "")
                headers.append((compact, cursor))
            }
            cursor = lineEnd < text.endIndex ? text.index(after: lineEnd) : text.endIndex
        }

        return headers.enumerated().map { index, header in
            let end = index + 1 < headers.count ? headers[index + 1].start : text.endIndex
            return TableBlock(name: header.name, range: header.start..<end)
        }
    }

    private static func value(named key: String, in block: String) -> String? {
        for line in block.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(key) else { continue }
            let remainder = trimmed.dropFirst(key.count).drop(while: { $0 == " " || $0 == "\t" })
            guard remainder.first == "=" else { continue }
            let value = remainder.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
            return decodeTOMLString(String(value))
        }
        return nil
    }

    private static func decodeTOMLString(_ raw: String) -> String? {
        guard let quote = raw.first, quote == "\"" || quote == "'" else { return nil }
        var escaped = false
        var end = raw.index(after: raw.startIndex)
        while end < raw.endIndex {
            let character = raw[end]
            if quote == "\"" && character == "\\" && !escaped {
                escaped = true
                end = raw.index(after: end)
                continue
            }
            if character == quote && !escaped {
                let token = String(raw[raw.startIndex...end])
                if quote == "'" {
                    return String(token.dropFirst().dropLast())
                }
                return try? JSONDecoder().decode(String.self, from: Data(token.utf8))
            }
            escaped = false
            end = raw.index(after: end)
        }
        return nil
    }

    private static func isOwned(command: String, managedCommand: String) -> Bool {
        command == managedCommand || (
            HookInstaller.isCurrentCommand(command)
                && command.contains("--source")
                && command.contains("kimi-code")
        )
    }

    /// The comment on every table this app writes. Masko for Mac writes
    /// "Masko Desktop managed Kimi Code hook." on its own tables.
    static let managedComment = "Masko Agent managed Kimi Code hook."

    /// A table without a readable command that still looks like ours. Only
    /// Masko Agent's marker or binary count, never Masko for Mac's.
    private static func looksMaskoManaged(_ block: String) -> Bool {
        block.contains(managedComment)
            || (block.contains(HookInstaller.binaryPath) && block.contains("kimi-code"))
    }

    private static func tomlString(_ value: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(value),
              let encoded = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return encoded
    }

    // MARK: - Disk I/O

    private static func read(path: String) throws -> String {
        guard FileManager.default.fileExists(atPath: path) else { return "" }
        do {
            return try String(contentsOfFile: path, encoding: .utf8)
        } catch {
            throw InstallError.settingsUnreadable(path: path)
        }
    }

    private static func write(_ text: String, path: String) throws {
        try HookInstaller.writeIfChanged(Data(text.utf8), toPath: path)
    }

    private static let disabledKey = "integration.kimi-code.hooksDisabled"

    private static func setExplicitlyDisabled(_ disabled: Bool) {
        HookInstaller.setDisabledFlag(disabled, disabledKey)
    }
}
