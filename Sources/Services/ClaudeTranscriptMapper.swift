import Foundation

/// Pure parsing of Claude Code transcript JSONL lines into the small set of
/// signals the monitor cares about. No I/O, no state — every function takes a
/// single line and returns what it found, so it is trivially unit-testable
/// against captured fixtures.
///
/// Transcript shape (verified against Claude Code v2.1.x on disk):
/// - `{"type":"assistant","sessionId":..,"cwd":..,"message":{"role":"assistant",
///    "model":..,"stop_reason":"end_turn"|"tool_use","usage":{input_tokens,
///    output_tokens,cache_read_input_tokens,cache_creation_input_tokens}}}`
/// - `{"type":"system","subtype":"turn_duration","durationMs":..,"sessionId":..}`
/// - Subagent turns live in a separate `subagents/agent-*.jsonl` file and carry
///   the same assistant/usage shape.
enum ClaudeTranscriptMapper {

    /// A completed assistant turn parsed from one transcript line.
    struct AssistantTurn: Equatable {
        let sessionId: String?
        let cwd: String?
        let model: String?
        let inputTokens: Int
        let outputTokens: Int
        let cacheReadTokens: Int
        let cacheCreationTokens: Int
        /// `end_turn` => the agent finished and is awaiting the user.
        /// `tool_use` => more work is coming; the agent is still active.
        let stopReason: String?
        /// `message.id`. Claude Code writes one line per content block of a
        /// response (thinking, text, each tool use), every one with this id
        /// and the same usage, so the usage counts once per id.
        var messageId: String? = nil

        var endedTurn: Bool { stopReason == "end_turn" }
        var hasTokens: Bool { inputTokens + outputTokens > 0 }
    }

    /// Parse an assistant turn from a transcript line, or nil if the line is
    /// not an assistant message with a usage block.
    static func assistantTurn(from line: String) -> AssistantTurn? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = obj["message"] as? [String: Any],
              message["role"] as? String == "assistant",
              let usage = message["usage"] as? [String: Any] else {
            return nil
        }
        return AssistantTurn(
            sessionId: obj["sessionId"] as? String,
            cwd: obj["cwd"] as? String,
            model: message["model"] as? String,
            inputTokens: intValue(usage["input_tokens"]),
            outputTokens: intValue(usage["output_tokens"]),
            cacheReadTokens: intValue(usage["cache_read_input_tokens"]),
            cacheCreationTokens: intValue(usage["cache_creation_input_tokens"]),
            stopReason: message["stop_reason"] as? String,
            messageId: message["id"] as? String
        )
    }

    /// True if the line is a genuine **user prompt** - the start of a new turn -
    /// as opposed to a mid-turn `tool_result` user record (which also has
    /// `role: user`). Verified against on-disk transcripts:
    ///   - real prompt: `message.content` is a string, OR an array of `text`
    ///     blocks with NO `tool_result` block.
    ///   - tool result: `message.content` is an array containing a
    ///     `{type: tool_result}` block (and carries a top-level `toolUseResult`).
    /// Meta and sidechain (subagent) records are never turn starts.
    static func isUserPrompt(_ line: String) -> Bool {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["type"] as? String == "user",
              (obj["isMeta"] as? Bool) != true,
              (obj["isSidechain"] as? Bool) != true,
              let message = obj["message"] as? [String: Any],
              message["role"] as? String == "user" else {
            return false
        }
        if let text = userMessageText(message)?.trimmingCharacters(in: .whitespacesAndNewlines) {
            // An Escape interrupt is also written as a `user` text record
            // (`[Request interrupted by user]` or `... for tool use]`); neither
            // is a new prompt, so exclude any interrupt variant by its prefix.
            if text.contains(interruptPrefix) { return false }
            // Slash-command and local-command-output records are system-injected
            // `user` records, not text the user typed (e.g.
            // `<command-name>/compact</command-name>`, `<local-command-stdout>…`).
            // Treating them as prompts would fire a phantom turn close+reopen, so
            // exclude the known wrapper prefixes.
            if text.hasPrefix("<command-") || text.hasPrefix("<local-command-") { return false }
        }
        // A string content is always a real prompt.
        if message["content"] is String { return true }
        // An array content is a prompt only if it carries no tool_result block.
        if let blocks = message["content"] as? [[String: Any]] {
            return !blocks.contains { ($0["type"] as? String) == "tool_result" }
        }
        return false
    }

    /// Common prefix of every Escape-interrupt marker Claude writes, covering
    /// both `[Request interrupted by user]` and the `... for tool use]` variant.
    /// Used to exclude all interrupts from being read as new prompts.
    static let interruptPrefix = "[Request interrupted by user"

    /// True if the line is a real user interrupt (Escape) that ends the turn -
    /// the `[Request interrupted by user]` marker, excluding the `for tool use`
    /// variant (a transient tool-cancel where the agent keeps going), matching
    /// the long-standing interrupt-observer behavior.
    static func isUserInterrupt(_ line: String) -> Bool {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["type"] as? String == "user",
              (obj["isMeta"] as? Bool) != true,
              (obj["isSidechain"] as? Bool) != true,
              let message = obj["message"] as? [String: Any],
              let text = userMessageText(message) else {
            return false
        }
        return text.contains(interruptPrefix) && !text.contains("for tool use")
    }

    /// Flatten a user message's content (string or array of text blocks) to a
    /// single string for marker matching.
    private static func userMessageText(_ message: [String: Any]) -> String? {
        if let s = message["content"] as? String { return s }
        if let blocks = message["content"] as? [[String: Any]] {
            let texts = blocks.compactMap { $0["text"] as? String }
            return texts.isEmpty ? nil : texts.joined(separator: "\n")
        }
        return nil
    }

    /// True if the line is a `system`/`turn_duration` record, which Claude
    /// emits when a turn completes. A useful corroborating idle signal.
    static func isTurnDuration(_ line: String) -> Bool {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        // Claude Code wrote `turn_duration` at the end of a turn; newer
        // versions (and the Claude desktop app) write `stop_hook_summary`
        // instead, once the Stop hooks ran. Either one ends the turn.
        guard obj["type"] as? String == "system", let subtype = obj["subtype"] as? String else { return false }
        return subtype == "turn_duration" || subtype == "stop_hook_summary"
    }

    /// Extract a session id from any transcript line (every record carries one).
    static func sessionId(from line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj["sessionId"] as? String
    }

    /// Session id encoded in a transcript filename: `<sessionId>.jsonl`.
    static func sessionId(fromFileURL fileURL: URL) -> String {
        fileURL.deletingPathExtension().lastPathComponent
    }

    private static func intValue(_ value: Any?) -> Int {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) ?? 0 }
        return 0
    }
}
