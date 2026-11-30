import Foundation

/// Lightweight identifier for the coding agent that produced an event or owns a session.
///
/// This enum is intentionally display-logic-free. Agent names for the UI
/// come from ``AgentConnectionTarget/displayName``. Add a case only when the
/// provider needs a typed key for session records or legacy `SessionStore`
/// state.
enum AgentSource: String, Codable, CaseIterable, Identifiable {
    case claudeCode
    case codex
    case kimiCode
    case grokBuild
    case openCode
    case cursor
    case hermes
    case unknown

    var id: String { rawValue }

    /// Saved sessions may name a source this version no longer has; they load
    /// as `.unknown` instead of failing the whole saved session list.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AgentSource(rawValue: raw) ?? .unknown
    }

    var appId: String {
        switch self {
        case .claudeCode: return "claude-code"
        case .codex: return "codex"
        case .kimiCode: return "kimi-code"
        case .grokBuild: return "grok-build"
        case .openCode: return "opencode"
        case .cursor: return "cursor"
        case .hermes: return "hermes"
        case .unknown: return "unknown"
        }
    }

    /// How every analytics event names the agent: its hyphen app id,
    /// `unknown` for `.unknown`.
    var analyticsAppId: String { appId }

    init?(appId: String) {
        guard let source = Self.allCases.first(where: { $0 != .unknown && $0.appId == appId }) else {
            return nil
        }
        self = source
    }

    /// Parse from the raw `source` string on a hook event, with the same
    /// table as ``AgentEvent/assistantClientKind`` (invariant I30). A missing
    /// source is `.unknown` here: only a live hook without one is read as
    /// Claude Code (or Cursor by its hook name), which needs the event.
    init(rawSource: String?) {
        guard let rawSource else {
            self = .unknown
            return
        }
        switch AgentEvent.assistantClientKind(forSource: rawSource) {
        case .claude: self = .claudeCode
        case .codex, .codexCLI, .codexDesktop: self = .codex
        case .kimiCode: self = .kimiCode
        case .grokBuild: self = .grokBuild
        case .openCode: self = .openCode
        case .cursor: self = .cursor
        case .hermes: self = .hermes
        case .unknown: self = .unknown
        }
    }
}
