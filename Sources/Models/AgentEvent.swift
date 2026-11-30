import Foundation

/// A single agent hook event, decoded from the JSON that hook scripts forward.
/// Used by every agent adapter (Claude Code, Codex, Kimi Code, Grok Build,
/// OpenCode, Cursor and Hermes).
struct AgentEvent: Identifiable, Codable {
    let id: UUID
    let hookEventName: String
    let sessionId: String?
    let cwd: String?
    let permissionMode: String?

    // Transcript
    let transcriptPath: String?

    // Tool events
    let toolName: String?
    let toolInput: [String: AnyCodable]?
    let toolResponse: [String: AnyCodable]?
    let toolUseId: String?

    // Notification events
    let message: String?
    let title: String?
    let notificationType: String?

    // Session events
    let source: String?
    let reason: String?
    let status: String?
    let model: String?

    // Stop events
    let stopHookActive: Bool?
    let lastAssistantMessage: String?

    // Token usage (present in Stop events from Claude Code)
    let inputTokens: Int?
    let outputTokens: Int?
    let cacheCreationInputTokens: Int?
    let cacheReadInputTokens: Int?

    // Subagent events
    let agentId: String?
    let agentType: String?

    // Task events
    let taskId: String?
    let taskSubject: String?

    // Permission suggestions (e.g. "always allow in folder")
    let permissionSuggestions: [AnyCodable]?

    // Terminal PID (injected by hook script — walk up process tree to find terminal app)
    let terminalPid: Int?

    // Shell PID (injected by hook script — the zsh/bash PID that VS Code Terminal.processId returns)
    let shellPid: Int?

    // The Claude desktop app's own id for the session (`local_…`), injected
    // by hook-sender from CLAUDE_CODE_HOST_SESSION_ID. It opens that exact
    // conversation: claude://code/continue?session=<id>.
    let hostSessionId: String?

    // The text the person sent (UserPromptSubmit / beforeSubmitPrompt).
    let prompt: String?

    // The agent's own name for the session, when it sends one (Kimi Code).
    let sessionTitle: String?

    // Timestamp (set locally when received)
    let receivedAt: Date

    var eventType: HookEventType? {
        HookEventType(rawValue: hookEventName)
    }

    var projectName: String? {
        cwd.flatMap { URL(fileURLWithPath: $0).lastPathComponent }
    }

    enum AssistantClientKind {
        case claude
        case codexCLI
        case codexDesktop
        case codex
        case kimiCode
        case grokBuild
        case openCode
        case cursor
        case hermes
        case unknown
    }

    var assistantClientKind: AssistantClientKind {
        guard let source else {
            return Self.looksLikeCursorHookName(hookEventName) ? .cursor : .claude
        }
        return Self.assistantClientKind(forSource: source)
    }

    /// The one table that names an agent from a `source` string;
    /// ``AgentSource/init(rawSource:)`` reads it too, so the two never
    /// disagree (invariant I30).
    static func assistantClientKind(forSource source: String) -> AssistantClientKind {
        let value = source.lowercased()
        if value == "claude-code" || value == "claude" || value == "claude_code" || value == "claudecode" {
            return .claude
        }
        if value == "cursor" || value.hasPrefix("cursor-") {
            return .cursor
        }
        if value == "codex-desktop" || value == "vscode" {
            return .codexDesktop
        }
        if value == "codex-cli" || value == "cli" || value.contains("codex_cli") {
            return .codexCLI
        }
        if value == "codex" {
            return .codex
        }
        if value == "kimi-code" || value == "kimi_code" || value == "kimi" {
            return .kimiCode
        }
        if value == "grok-build" || value == "grok_build" || value == "grok" {
            return .grokBuild
        }
        if value == "opencode" || value == "open-code" || value == "open_code" {
            return .openCode
        }
        if value == "hermes" || value == "hermes-agent" || value == "hermes-desktop" || value == "nous-hermes" {
            return .hermes
        }
        return .unknown
    }

    /// The same text for equal tool inputs, whatever their key order: a
    /// dedupe key part. Empty for no input.
    static func stableDigest(_ input: [String: AnyCodable]?) -> String {
        guard let input, !input.isEmpty else { return "" }
        let object = input.mapValues(\.value)
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return ""
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Cursor's hook names are the ones Masko installs for it.
    private static func looksLikeCursorHookName(_ name: String) -> Bool {
        HookInstaller.cursor.events.contains(name)
    }

    var assistantDisplayName: String {
        switch assistantClientKind {
        case .claude:
            return "Claude Code"
        case .codexCLI, .codexDesktop, .codex:
            return "Codex"
        case .kimiCode:
            return "Kimi Code"
        case .grokBuild:
            return "Grok Build"
        case .openCode:
            return "OpenCode"
        case .cursor:
            return "Cursor"
        case .hermes:
            return "Hermes"
        case .unknown:
            return "Unknown Assistant"
        }
    }

    var analyticsSource: String {
        if let source = source?.trimmingCharacters(in: .whitespacesAndNewlines),
           !source.isEmpty {
            return source
        }

        switch assistantClientKind {
        case .claude:
            return "claude-code"
        case .codexCLI:
            return "codex-cli"
        case .codexDesktop:
            return "codex-desktop"
        case .codex:
            return "codex"
        case .kimiCode:
            return "kimi-code"
        case .grokBuild:
            return "grok-build"
        case .openCode:
            return "opencode"
        case .cursor:
            return "cursor"
        case .hermes:
            return "hermes"
        case .unknown:
            return "unknown"
        }
    }

    var isLikelyCodexQuestionPrompt: Bool {
        guard [.codexCLI, .codexDesktop, .codex].contains(assistantClientKind) else { return false }
        return Self.looksLikeQuestionPrompt(message ?? lastAssistantMessage)
    }

    static func looksLikeQuestionPrompt(_ text: String?) -> Bool {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return false
        }
        return trimmed.hasSuffix("?") || trimmed.contains("[question-issued]")
    }

    enum CodingKeys: String, CodingKey {
        case hookEventName = "hook_event_name"
        case sessionId = "session_id"
        case cwd
        case permissionMode = "permission_mode"
        case transcriptPath = "transcript_path"
        case toolName = "tool_name"
        case toolInput = "tool_input"
        case toolResponse = "tool_response"
        case toolUseId = "tool_use_id"
        case message
        case title
        case notificationType = "notification_type"
        case source
        case reason
        case status
        case model
        case stopHookActive = "stop_hook_active"
        case lastAssistantMessage = "last_assistant_message"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cacheCreationInputTokens = "cache_creation_input_tokens"
        case cacheReadInputTokens = "cache_read_input_tokens"
        case agentId = "agent_id"
        case agentType = "agent_type"
        case taskId = "task_id"
        case taskSubject = "task_subject"
        case permissionSuggestions = "permission_suggestions"
        case terminalPid = "terminal_pid"
        case shellPid = "shell_pid"
        case hostSessionId = "host_session_id"
        case prompt
        case sessionTitle = "session_title"
        case receivedAt
    }

    private enum AliasCodingKeys: String, CodingKey {
        case callId = "call_id"
        case toolCallId = "tool_call_id"
        case action
        case text
        case turnId = "turn_id"
        case conversationId = "conversation_id"
        case generationId = "generation_id"
        case workspaceRoots = "workspace_roots"
        case cursorVersion = "cursor_version"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let aliases = try decoder.container(keyedBy: AliasCodingKeys.self)
        self.id = UUID()
        self.hookEventName = try container.decode(String.self, forKey: .hookEventName)
        self.sessionId = try container.decodeIfPresent(String.self, forKey: .sessionId)
            ?? aliases.decodeIfPresent(String.self, forKey: .conversationId)
            ?? aliases.decodeIfPresent(String.self, forKey: .generationId)
        self.cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
            ?? aliases.decodeIfPresent([String].self, forKey: .workspaceRoots)?.first
        self.permissionMode = try container.decodeIfPresent(String.self, forKey: .permissionMode)
        self.transcriptPath = try container.decodeIfPresent(String.self, forKey: .transcriptPath)
        self.toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
        self.toolInput = try container.decodeIfPresent([String: AnyCodable].self, forKey: .toolInput)
        self.toolResponse = Self.decodeFlexibleObject(
            from: container,
            forKey: .toolResponse,
            scalarKey: "output"
        )
        self.toolUseId = try container.decodeIfPresent(String.self, forKey: .toolUseId)
            ?? aliases.decodeIfPresent(String.self, forKey: .callId)
            ?? aliases.decodeIfPresent(String.self, forKey: .toolCallId)
        self.message = try container.decodeIfPresent(String.self, forKey: .message)
            ?? aliases.decodeIfPresent(String.self, forKey: .action)
            ?? aliases.decodeIfPresent(String.self, forKey: .text)
        self.title = try container.decodeIfPresent(String.self, forKey: .title)
        self.notificationType = try container.decodeIfPresent(String.self, forKey: .notificationType)
        self.source = try container.decodeIfPresent(String.self, forKey: .source)
        self.reason = try container.decodeIfPresent(String.self, forKey: .reason)
        self.status = try container.decodeIfPresent(String.self, forKey: .status)
        self.model = try container.decodeIfPresent(String.self, forKey: .model)
            ?? aliases.decodeIfPresent(String.self, forKey: .cursorVersion)
        self.stopHookActive = try container.decodeIfPresent(Bool.self, forKey: .stopHookActive)
        self.lastAssistantMessage = try container.decodeIfPresent(String.self, forKey: .lastAssistantMessage)
        self.agentId = try container.decodeIfPresent(String.self, forKey: .agentId)
        self.agentType = try container.decodeIfPresent(String.self, forKey: .agentType)
        self.taskId = try container.decodeIfPresent(String.self, forKey: .taskId)
            ?? Self.decodeStringOrInteger(from: aliases, forKey: .turnId)
        self.taskSubject = try container.decodeIfPresent(String.self, forKey: .taskSubject)
        self.permissionSuggestions = try container.decodeIfPresent([AnyCodable].self, forKey: .permissionSuggestions)
        self.terminalPid = try container.decodeIfPresent(Int.self, forKey: .terminalPid)
        self.shellPid = try container.decodeIfPresent(Int.self, forKey: .shellPid)
        self.hostSessionId = try container.decodeIfPresent(String.self, forKey: .hostSessionId)
        self.prompt = Self.promptText(from: container)
        self.sessionTitle = try? container.decodeIfPresent(String.self, forKey: .sessionTitle)
        self.inputTokens = try container.decodeIfPresent(Int.self, forKey: .inputTokens)
        self.outputTokens = try container.decodeIfPresent(Int.self, forKey: .outputTokens)
        self.cacheCreationInputTokens = try container.decodeIfPresent(Int.self, forKey: .cacheCreationInputTokens)
        self.cacheReadInputTokens = try container.decodeIfPresent(Int.self, forKey: .cacheReadInputTokens)
        self.receivedAt = Date()
    }

    static func decodeFlexibleObject<Key: CodingKey>(
        from container: KeyedDecodingContainer<Key>,
        forKey key: Key,
        scalarKey: String
    ) -> [String: AnyCodable]? {
        if let object = try? container.decodeIfPresent([String: AnyCodable].self, forKey: key) {
            return object
        }
        if let scalar = try? container.decodeIfPresent(AnyCodable.self, forKey: key) {
            return [scalarKey: scalar]
        }
        return nil
    }

    /// Some hook protocols use a numeric turn identifier even though Masko's
    /// cross-agent session model stores identifiers as strings. Kimi Code
    /// 0.36.1 does this for TurnStarted and Interrupt events.
    private static func decodeStringOrInteger<Key: CodingKey>(
        from container: KeyedDecodingContainer<Key>,
        forKey key: Key
    ) -> String? {
        if let value = try? container.decode(String.self, forKey: key) {
            return value
        }
        if let value = try? container.decode(Int.self, forKey: key) {
            return String(value)
        }
        return nil
    }

    init(
        hookEventName: String,
        sessionId: String? = nil,
        cwd: String? = nil,
        permissionMode: String? = nil,
        transcriptPath: String? = nil,
        toolName: String? = nil,
        toolInput: [String: AnyCodable]? = nil,
        toolResponse: [String: AnyCodable]? = nil,
        toolUseId: String? = nil,
        message: String? = nil,
        title: String? = nil,
        notificationType: String? = nil,
        source: String? = nil,
        reason: String? = nil,
        status: String? = nil,
        model: String? = nil,
        stopHookActive: Bool? = nil,
        lastAssistantMessage: String? = nil,
        agentId: String? = nil,
        agentType: String? = nil,
        taskId: String? = nil,
        taskSubject: String? = nil,
        permissionSuggestions: [AnyCodable]? = nil,
        terminalPid: Int? = nil,
        shellPid: Int? = nil,
        hostSessionId: String? = nil,
        prompt: String? = nil,
        sessionTitle: String? = nil,
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        cacheCreationInputTokens: Int? = nil,
        cacheReadInputTokens: Int? = nil
    ) {
        self.id = UUID()
        self.hookEventName = hookEventName
        self.sessionId = sessionId
        self.cwd = cwd
        self.permissionMode = permissionMode
        self.transcriptPath = transcriptPath
        self.toolName = toolName
        self.toolInput = toolInput
        self.toolResponse = toolResponse
        self.toolUseId = toolUseId
        self.message = message
        self.title = title
        self.notificationType = notificationType
        self.source = source
        self.reason = reason
        self.status = status
        self.model = model
        self.stopHookActive = stopHookActive
        self.lastAssistantMessage = lastAssistantMessage
        self.agentId = agentId
        self.agentType = agentType
        self.taskId = taskId
        self.taskSubject = taskSubject
        self.terminalPid = terminalPid
        self.shellPid = shellPid
        self.hostSessionId = hostSessionId
        self.prompt = prompt
        self.sessionTitle = sessionTitle
        self.permissionSuggestions = permissionSuggestions
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationInputTokens = cacheCreationInputTokens
        self.cacheReadInputTokens = cacheReadInputTokens
        self.receivedAt = Date()
    }

}

extension AgentEvent {
    /// A prompt is plain text (Claude Code, Codex, Cursor) or a list of message
    /// parts whose text parts make the message (Kimi Code).
    fileprivate static func promptText(from container: KeyedDecodingContainer<CodingKeys>) -> String? {
        if let text = try? container.decodeIfPresent(String.self, forKey: .prompt) { return text }
        guard let parts = try? container.decodeIfPresent([AnyCodable].self, forKey: .prompt) else { return nil }
        let texts = parts.compactMap { part -> String? in
            if let text = part.value as? String { return text }
            return (part.value as? [String: Any])?["text"] as? String
        }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }
}
