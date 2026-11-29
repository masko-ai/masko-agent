import Foundation

/// Neutral source identity for Control-layer routing and delivery.
///
/// `AgentSource` is still used by legacy notification/session models, but
/// general Control paths must preserve arbitrary app and plugin ids.
struct ControlSource: Equatable, Hashable {
    let rawId: String

    init(_ rawId: String?, fallback: String = "unknown") {
        let trimmed = rawId?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            self.rawId = trimmed
        } else {
            self.rawId = fallback
        }
    }

    var legacyAgentSource: AgentSource {
        AgentSource(rawSource: rawId)
    }

    var isCodexAgent: Bool {
        legacyAgentSource == .codex
    }
}
