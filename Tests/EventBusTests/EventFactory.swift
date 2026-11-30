import Foundation
@testable import masko

/// Convenience constructors for ``AgentEvent`` used throughout the test
/// suites. Every helper accepts optional overrides so a single line can
/// spell out the shape of a test event.
enum EventFactory {

    /// Build a permission event. Every field has a default, and the
    /// defaults include a UUID so each call produces a unique event
    /// — this keeps tests isolated from the on-disk dedup cache in
    /// `NotificationStore`, which would otherwise drop subsequent
    /// calls with the same (session, tool, signature) shape.
    static func makePermission(
        sourceId: String = "claude-code",
        toolName: String = "Bash",
        command: String? = nil,
        toolUseId: String? = nil,
        sessionId: String? = nil,
        withoutToolUseId: Bool = false
    ) -> AgentEvent {
        let token = UUID().uuidString.prefix(8)
        return AgentEvent(
            hookEventName: "PermissionRequest",
            sessionId: sessionId ?? "session-\(token)",
            cwd: "/tmp/test",
            toolName: toolName,
            toolInput: ["command": AnyCodable(command ?? "cmd-\(token)")],
            toolUseId: withoutToolUseId ? nil : toolUseId ?? "tu-\(token)",
            source: sourceId
        )
    }

    static func makeAskQuestion(
        sourceId: String = "claude-code",
        question: String = "Which branch?",
        options: [String] = ["main", "develop"],
        sessionId: String = "session-1"
    ) -> AgentEvent {
        // Build the same shape the real Claude Code hook produces after
        // JSON decoding: questions is [[String: Any]], not [[String: AnyCodable]].
        let questionDict: [String: Any] = [
            "question": question,
            "options": options.map { ["label": $0] }
        ]
        return AgentEvent(
            hookEventName: "PermissionRequest",
            sessionId: sessionId,
            cwd: "/tmp/test",
            toolName: "AskUserQuestion",
            toolInput: ["questions": AnyCodable([questionDict])],
            source: sourceId
        )
    }

    static func makePreToolUse(
        sourceId: String = "claude-code",
        toolName: String = "Bash",
        toolUseId: String,
        sessionId: String = "session-1"
    ) -> AgentEvent {
        AgentEvent(
            hookEventName: "PreToolUse",
            sessionId: sessionId,
            cwd: "/tmp/test",
            toolName: toolName,
            toolInput: ["command": AnyCodable("echo hi")],
            toolUseId: toolUseId,
            source: sourceId
        )
    }

    static func makeSessionStart(
        sourceId: String = "claude-code",
        sessionId: String = "session-1"
    ) -> AgentEvent {
        AgentEvent(
            hookEventName: "SessionStart",
            sessionId: sessionId,
            cwd: "/tmp/test",
            source: sourceId
        )
    }
}
