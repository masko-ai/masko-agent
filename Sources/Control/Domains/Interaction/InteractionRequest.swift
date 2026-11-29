import Foundation

// MARK: - Permission suggestion model (matches Claude Code protocol)

struct PermissionSuggestion: Identifiable {
    let id = UUID()
    let type: String              // "addRules" or "setMode"
    let destination: String?      // "session" or "localSettings"
    let behavior: String?         // "allow" (for addRules)
    let rules: [[String: String]]? // [{toolName, ruleContent}] (for addRules)
    let mode: String?             // e.g. "acceptEdits" (for setMode)

    var displayLabel: String {
        switch type {
        case "addRules":
            guard let firstRule = rules?.first else { return "Always allow" }
            let toolName = firstRule["toolName"] ?? "tool"
            let ruleContent = firstRule["ruleContent"] ?? ""
            // Show a compact version of the rule
            if ruleContent.contains("**") {
                // Path glob like //Users/.../masko-desktop/**
                let short = URL(fileURLWithPath: ruleContent.replacingOccurrences(of: "/**", with: "")).lastPathComponent
                return "Allow \(toolName) in \(short)/"
            } else if !ruleContent.isEmpty {
                // Exact command like "make desktop-build"
                let short = ruleContent.count > 30 ? String(ruleContent.prefix(27)) + "..." : ruleContent
                return "Always allow `\(short)`"
            }
            return "Always allow \(toolName)"
        case "setMode":
            switch mode {
            case "acceptEdits": return "Auto-accept edits"
            case "plan": return "Switch to plan mode"
            default: return mode ?? "Set mode"
            }
        default:
            return type
        }
    }

    /// Convert back to dict for JSON response
    var toDict: [String: Any] {
        var d: [String: Any] = ["type": type]
        if let destination { d["destination"] = destination }
        if let behavior { d["behavior"] = behavior }
        if let rules { d["rules"] = rules }
        if let mode { d["mode"] = mode }
        return d
    }
}

// MARK: - Parsed question models

struct ParsedQuestion {
    let question: String
    let header: String?
    let options: [ParsedOption]
    let multiSelect: Bool
}

struct ParsedOption {
    let label: String
    let description: String?
}

// MARK: - Permission decision

enum PermissionDecision: String {
    case allow
    case deny

    var httpResponse: (status: String, body: String, exitCode: Int) {
        switch self {
        case .allow:
            let json = """
            {"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}
            """
            return ("200 OK", json, 0)
        case .deny:
            let json = """
            {"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny"}}}
            """
            return ("403 Forbidden", json, 2)
        }
    }
}

// MARK: - Interaction request facts

struct InteractionRequest: Identifiable {
    let id: UUID
    let sessionId: String?
    let agentId: String?
    let toolName: String?
    let toolInput: [String: AnyCodable]?
    let toolUseId: String?
    let permissionSuggestions: [AnyCodable]?
    let terminalPid: Int?
    let shellPid: Int?
    let projectDir: String?
    let projectName: String?
    let source: String?
    let notificationType: String?
    let title: String?
    let message: String?
    let transcriptPath: String?
    let receivedAt: Date
    let assistantDisplayName: String
    let prefersNewestInteractiveCodexProcess: Bool

    init(
        id: UUID,
        sessionId: String? = nil,
        agentId: String? = nil,
        toolName: String? = nil,
        toolInput: [String: AnyCodable]? = nil,
        toolUseId: String? = nil,
        permissionSuggestions: [AnyCodable]? = nil,
        terminalPid: Int? = nil,
        shellPid: Int? = nil,
        projectDir: String? = nil,
        projectName: String? = nil,
        source: String? = nil,
        notificationType: String? = nil,
        title: String? = nil,
        message: String? = nil,
        transcriptPath: String? = nil,
        receivedAt: Date = Date(),
        assistantDisplayName: String,
        prefersNewestInteractiveCodexProcess: Bool = false
    ) {
        self.id = id
        self.sessionId = sessionId
        self.agentId = agentId
        self.toolName = toolName
        self.toolInput = toolInput
        self.toolUseId = toolUseId
        self.permissionSuggestions = permissionSuggestions
        self.terminalPid = terminalPid
        self.shellPid = shellPid
        self.projectDir = projectDir
        self.projectName = projectName
        self.source = source
        self.notificationType = notificationType
        self.title = title
        self.message = message
        self.transcriptPath = transcriptPath
        self.receivedAt = receivedAt
        self.assistantDisplayName = assistantDisplayName
        self.prefersNewestInteractiveCodexProcess = prefersNewestInteractiveCodexProcess
    }

    var terminalFocusTarget: TerminalFocusTarget {
        TerminalFocusTarget(
            terminalPid: terminalPid,
            shellPid: shellPid,
            projectDir: projectDir,
            sessionId: sessionId,
            source: source,
            prefersNewestInteractiveCodexProcess: prefersNewestInteractiveCodexProcess
        )
    }

    var cwd: String? { projectDir }

    var toolInputValues: [String: Any] {
        guard let toolInput else { return [:] }
        var out: [String: Any] = [:]
        for (key, value) in toolInput { out[key] = value.value }
        return out
    }
}

extension InteractionRequest {
    var permissionSuggestionsDisplay: [PermissionSuggestion] {
        guard let raw = permissionSuggestions else { return [] }
        return raw.compactMap { item -> PermissionSuggestion? in
            guard let dict = item.value as? [String: Any],
                  let type = dict["type"] as? String else { return nil }

            var rules: [[String: String]]?
            if let rawRules = dict["rules"] as? [[String: Any]] {
                rules = rawRules.map { rule in
                    var r: [String: String] = [:]
                    if let t = rule["toolName"] as? String { r["toolName"] = t }
                    if let c = rule["ruleContent"] as? String { r["ruleContent"] = c }
                    return r
                }
            }

            return PermissionSuggestion(
                type: type,
                destination: dict["destination"] as? String,
                behavior: dict["behavior"] as? String,
                rules: rules,
                mode: dict["mode"] as? String
            )
        }
    }

    var parsedQuestions: [ParsedQuestion]? {
        guard toolName == "AskUserQuestion" else { return nil }
        guard let input = toolInput else { return nil }
        guard let rawQuestions = input["questions"]?.value else { return nil }

        let questionsArray: [Any]
        if let arr = rawQuestions as? [[String: Any]] {
            questionsArray = arr
        } else if let arr = rawQuestions as? [Any] {
            questionsArray = arr
        } else {
            print("[masko-agent] parsedQuestions: unexpected type for questions: \(type(of: rawQuestions))")
            return nil
        }

        let result = questionsArray.compactMap { element -> ParsedQuestion? in
            let q: [String: Any]
            if let dict = element as? [String: Any] {
                q = dict
            } else if let dict = element as? [String: AnyCodable] {
                q = dict.mapValues(\.value)
            } else {
                return nil
            }

            guard let text = q["question"] as? String else { return nil }
            let header = q["header"] as? String
            let multiSelect = q["multiSelect"] as? Bool ?? false

            let rawOptions: [Any]
            if let opts = q["options"] as? [[String: Any]] {
                rawOptions = opts
            } else if let opts = q["options"] as? [Any] {
                rawOptions = opts
            } else {
                rawOptions = []
            }

            let options = rawOptions.compactMap { optElement -> ParsedOption? in
                let opt: [String: Any]
                if let d = optElement as? [String: Any] {
                    opt = d
                } else if let d = optElement as? [String: AnyCodable] {
                    opt = d.mapValues(\.value)
                } else {
                    return nil
                }
                guard let label = opt["label"] as? String else { return nil }
                return ParsedOption(label: label, description: opt["description"] as? String)
            }
            return ParsedQuestion(question: text, header: header, options: options, multiSelect: multiSelect)
        }
        return result.isEmpty ? nil : result
    }

    var toolInputPreview: String {
        guard let input = toolInput else { return "" }
        let raw: String
        if let command = input["command"]?.value as? String {
            raw = command
        } else if let command = input["cmd"]?.value as? String {
            raw = command
        } else if let path = input["file_path"]?.value as? String {
            raw = path
        } else if let path = input["path"]?.value as? String {
            raw = path
        } else if let questions = input["questions"]?.value as? [[String: Any]],
                  let firstQ = questions.first,
                  let questionText = firstQ["question"] as? String {
            raw = questionText
        } else if let first = input.values.first(where: { ($0.value as? String)?.isEmpty == false }),
                  let str = first.value as? String {
            raw = str
        } else {
            return ""
        }
        let clean = raw.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if clean.count > 200 {
            return String(clean.prefix(200)) + "..."
        }
        return clean
    }

    var fullToolInputText: String {
        guard let input = toolInput else { return "" }
        let raw: String
        if let command = input["command"]?.value as? String {
            raw = command
        } else if let command = input["cmd"]?.value as? String {
            raw = command
        } else if let content = input["content"]?.value as? String {
            raw = content
        } else if let path = input["file_path"]?.value as? String {
            if let oldStr = input["old_string"]?.value as? String,
               let newStr = input["new_string"]?.value as? String {
                raw = "\(path)\n\n-\(oldStr)\n+\(newStr)"
            } else {
                raw = path
            }
        } else if let questions = input["questions"]?.value as? [[String: Any]] {
            raw = questions.compactMap { q in
                guard let text = q["question"] as? String else { return nil as String? }
                return text
            }.joined(separator: "\n\n")
        } else if let prompt = input["prompt"]?.value as? String {
            raw = prompt
        } else {
            raw = input.compactMap { key, val -> String? in
                guard let str = val.value as? String, !str.isEmpty else { return nil }
                return "\(key): \(str)"
            }.joined(separator: "\n")
        }
        return raw.trimmingCharacters(in: .whitespaces)
    }

    var planFileContent: String? {
        guard toolName == "ExitPlanMode" else { return nil }

        // The plan text in the tool input is preferred; files are only a
        // fallback for agents that send just a path.
        for key in ["planContent", "plan"] {
            if let content = toolInput?[key]?.value as? String {
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }

        guard let transcriptPath, let configRoot = claudeConfigRoot else { return nil }
        let planRoots = Self.planRoots(configRoot: configRoot)
        if let planPath = InteractionRequest.findPlanPath(
            inTranscript: transcriptPath,
            configRoot: configRoot
        ), let content = Self.readPlan(atPath: planPath, allowedRoots: planRoots) {
            return content
        }

        return InteractionRequest.readLatestPlanFile(
            transcriptPath: transcriptPath,
            configRoot: configRoot
        )
    }

    /// The registered Claude account that owns this request's transcript
    /// (`<configRoot>/projects/...`). Plans of a `CLAUDE_CONFIG_DIR` account
    /// live under the same root, never under `~/.claude`. The transcript
    /// path comes from the hook payload, so it is normalized (no `..`) and
    /// must match a registered account; any other path yields nil and no
    /// plan file is read.
    var claudeConfigRoot: String? {
        guard let transcriptPath, transcriptPath.hasPrefix("/") else { return nil }
        let normalized = URL(fileURLWithPath: transcriptPath).standardizedFileURL.path
        // Reads then check that the transcript really lies under
        // `<configRoot>/projects` (``AgentFileAccess``).
        return ClaudeAccountRegistry.account(forTranscriptPath: normalized)?.configDir
    }
}

struct InteractionResolution: Equatable {
    let requestId: UUID
    let toolName: String?
    let assistantDisplayName: String
    let receivedAt: Date
    /// The request's `source`. Analytics reads it to know whether the
    /// agent's `toolName` is a closed name or free text.
    var source: String? = nil
}

extension InteractionRequest {
    /// Plan files are shown on screen, so reads stop at 1 MB.
    static let maxPlanBytes = 1_024 * 1_024

    /// Where a Claude account keeps plans: `<configRoot>/plans` and
    /// `<configRoot>/projects/<project>/plans`.
    static func planRoots(configRoot: String) -> [String] {
        [configRoot + "/plans", configRoot + "/projects"]
    }

    static func readPlan(atPath path: String, allowedRoots: [String]) -> String? {
        guard let data = AgentFileAccess.readTrusted(
            path: path,
            allowedRoots: allowedRoots,
            maxBytes: maxPlanBytes
        ) else {
            return nil
        }
        // Decoding repairs a multi-byte character cut by the size cap.
        return String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Search transcript tail (~256KB) for the plan file path.
    /// `configRoot` is the account's config dir (from the transcript path);
    /// a `CLAUDE_CONFIG_DIR` account references plans under its own root, so
    /// its dir name is matched exactly like `.claude` is for the default.
    /// The transcript must lie under `<configRoot>/projects` and the plan
    /// found must lie under the same account's plan folders.
    static func findPlanPath(inTranscript path: String, configRoot: String) -> String? {
        guard let handle = AgentFileAccess.openTrusted(
            path: path,
            allowedRoots: [configRoot + "/projects"]
        ) else { return nil }
        defer { try? handle.close() }

        guard let fileSize = try? handle.seekToEnd(), fileSize > 0 else { return nil }
        let readSize = min(UInt64(262144), fileSize)
        guard (try? handle.seek(toOffset: fileSize - readSize)) != nil,
              let data = try? handle.readToEnd(),
              let text = String(data: data, encoding: .utf8) else { return nil }

        // Plans are referenced as `<rootName>/plans/<slug>.md` or
        // `<rootName>/projects/<project>/plans/<slug>.md`, `<rootName>`
        // being `.claude` for the default account.
        let rootURL = URL(fileURLWithPath: configRoot)
        let pattern = NSRegularExpression.escapedPattern(for: rootURL.lastPathComponent)
            + "/(?:projects/[^/]+/)?plans/[a-z0-9-]+\\.md"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard let lastMatch = matches.last, let range = Range(lastMatch.range, in: text) else {
            return nil
        }
        let fullPath = rootURL.deletingLastPathComponent().path + "/" + String(text[range])
        let allowedRoots = planRoots(configRoot: configRoot).compactMap(AgentFileAccess.realPath)
        guard let resolved = AgentFileAccess.realPath(fullPath),
              allowedRoots.contains(where: { AgentFileAccess.isPath(resolved, inside: $0) }) else {
            return nil
        }
        return fullPath
    }

    /// Fallback: the most recently modified plan of the verified account,
    /// from the plans folder next to the transcript
    /// (`<configRoot>/projects/<project>/plans`) and `<configRoot>/plans`.
    /// Nothing derived from the payload's `cwd` is used.
    static func readLatestPlanFile(transcriptPath: String?, configRoot: String) -> String? {
        var directories = [URL(fileURLWithPath: configRoot).appendingPathComponent("plans")]
        if let transcriptPath {
            directories.append(
                URL(fileURLWithPath: transcriptPath).standardizedFileURL
                    .deletingLastPathComponent()
                    .appendingPathComponent("plans")
            )
        }

        var candidates: [URL] = []
        for directory in directories where AgentFileAccess.isPlainDirectory(directory) {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
            ) else { continue }
            candidates.append(contentsOf: files.filter {
                $0.pathExtension == "md" && AgentFileAccess.isPlainFile($0)
            })
        }

        guard !candidates.isEmpty else { return nil }

        let sorted = candidates.sorted { a, b in
            let dateA = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let dateB = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return dateA > dateB
        }

        guard let latest = sorted.first else { return nil }
        return readPlan(atPath: latest.path, allowedRoots: planRoots(configRoot: configRoot))
    }
}
