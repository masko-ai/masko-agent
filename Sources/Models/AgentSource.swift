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

    /// Parse from the raw `source` string on a hook event.
    init(rawSource: String?) {
        guard let raw = rawSource?.lowercased() else {
            self = .unknown
            return
        }
        switch raw {
        case "claude_code", "claude-code", "claudecode":
            self = .claudeCode
        case "codex", "codex-cli", "codex-desktop":
            self = .codex
        case "kimi", "kimi-code", "kimi_code":
            self = .kimiCode
        case "grok", "grok-build", "grok_build":
            self = .grokBuild
        case "opencode", "open-code", "open_code":
            self = .openCode
        case "cursor", "cursor-cli", "cursor-desktop":
            self = .cursor
        case "hermes", "hermes-agent", "hermes-desktop", "nous-hermes":
            self = .hermes
        default:
            self = .unknown
        }
    }
}
