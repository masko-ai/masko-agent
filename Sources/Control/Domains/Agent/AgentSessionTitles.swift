import Foundation
import GRDB

/// A name for an agent session, so a toast or the session list says which
/// conversation it is, not only which project.
///
/// The agent's own title comes first, where it keeps one:
/// - Claude Code in the Claude app: the app's session file (``ClaudeDesktopSession``)
/// - OpenCode: `~/.local/share/opencode/opencode.db`, table `session`, column `title`
/// - Hermes: `~/.hermes/state.db`, table `sessions`, column `title`
/// - Codex: `~/.codex/session_index.jsonl`, `thread_name`
/// Every other session (Kimi, Grok, Cursor, Claude Code in a terminal) is
/// named after the first message the person sent in it.
enum AgentSessionTitles {
    struct Paths {
        var home: URL = FileManager.default.homeDirectoryForCurrentUser
        var claudeSessions: URL = ClaudeDesktopSession.sessionsRoot

        var openCodeDatabase: URL { home.appendingPathComponent(".local/share/opencode/opencode.db") }
        var hermesDatabase: URL { home.appendingPathComponent(".hermes/state.db") }
        var codexIndex: URL { home.appendingPathComponent(".codex/session_index.jsonl") }
    }

    /// The title the agent itself keeps for this session, or nil.
    static func agentTitle(
        source: AgentSource,
        sessionId: String,
        hostSessionId: String?,
        paths: Paths = Paths()
    ) -> String? {
        let raw: String?
        switch source {
        case .claudeCode:
            raw = hostSessionId.flatMap { ClaudeDesktopSession.title(hostSessionId: $0, root: paths.claudeSessions) }
        case .openCode:
            raw = read(paths.openCodeDatabase, "SELECT title FROM session WHERE id = ?", sessionId)
                .flatMap { $0.hasPrefix("New session") ? nil : $0 }
        case .hermes:
            raw = read(paths.hermesDatabase, "SELECT title FROM sessions WHERE id = ? OR session_key = ?", sessionId)
        case .codex:
            raw = codexThreadName(sessionId: sessionId, index: paths.codexIndex)
        default:
            raw = nil
        }
        return clean(raw)
    }

    /// A short name from the first message: its first line, at most 60
    /// characters.
    static func title(fromPrompt prompt: String?) -> String? {
        guard let line = prompt?
            .split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty }) else { return nil }
        let words = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard words.count > 60 else { return words }
        return String(words.prefix(59)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func clean(_ title: String?) -> String? {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return nil
        }
        return title
    }

    /// One text value from another app's database, opened read-only.
    private static func read(_ database: URL, _ sql: String, _ id: String) -> String? {
        guard FileManager.default.fileExists(atPath: database.path) else { return nil }
        var configuration = Configuration()
        configuration.readonly = true
        configuration.busyMode = .timeout(0.2)
        guard let queue = try? DatabaseQueue(path: database.path, configuration: configuration) else {
            return nil
        }
        let arguments = StatementArguments(Array(repeating: id, count: sql.components(separatedBy: "?").count - 1))
        return try? queue.read { db in
            try String.fetchOne(db, sql: sql, arguments: arguments)
        }
    }

    /// Codex appends a line per rename; the last one for the thread wins.
    private static func codexThreadName(sessionId: String, index: URL) -> String? {
        guard let text = try? String(contentsOf: index, encoding: .utf8) else { return nil }
        var name: String?
        for line in text.split(whereSeparator: \.isNewline) where line.contains(sessionId) {
            guard let data = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["id"] as? String == sessionId,
                  let threadName = json["thread_name"] as? String else { continue }
            name = threadName
        }
        return name
    }
}
