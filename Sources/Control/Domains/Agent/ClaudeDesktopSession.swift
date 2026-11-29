import Foundation

/// A conversation in the Claude desktop app, known by the app's own id
/// (`local_…`, which hook-sender reads from CLAUDE_CODE_HOST_SESSION_ID).
///
/// The app keeps one small JSON file per conversation under
/// `~/Library/Application Support/Claude/claude-code-sessions/<account>/<org>/`,
/// named after that id, with its `title`. `claude://code/continue?session=<id>`
/// opens the conversation itself.
enum ClaudeDesktopSession {
    static func isHostSessionId(_ id: String?) -> Bool {
        guard let id else { return false }
        return id.hasPrefix("local_") && id.count > 6
            && id.dropFirst(6).allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    /// The link that opens the conversation in the Claude app.
    static func link(hostSessionId: String) -> URL? {
        guard isHostSessionId(hostSessionId) else { return nil }
        var components = URLComponents()
        components.scheme = "claude"
        components.host = "code"
        components.path = "/continue"
        components.queryItems = [URLQueryItem(name: "session", value: hostSessionId)]
        return components.url
    }

    /// The conversation's title as the Claude app shows it, or nil.
    static func title(hostSessionId: String, root: URL = sessionsRoot) -> String? {
        guard let file = sessionFile(hostSessionId: hostSessionId, root: root),
              let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }

    static var sessionsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions", isDirectory: true)
    }

    /// The app's id for a Claude Code session (`cliSessionId` in its file),
    /// for sessions whose hooks did not carry it (started before Masko
    /// learned to read it). Scans the app's files at most once a minute.
    static func hostSessionId(forCliSessionId cliSessionId: String, root: URL = sessionsRoot) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let known = cliIndex[cliSessionId] { return known }
        // A session not found once (Claude Code in a terminal) is never
        // looked up again: each scan reads every file of the app's folder.
        guard !cliMisses.contains(cliSessionId),
              Date().timeIntervalSince(cliIndexBuiltAt) > 60 else { return nil }
        cliIndexBuiltAt = Date()
        defer { if cliIndex[cliSessionId] == nil { cliMisses.insert(cliSessionId) } }
        let fm = FileManager.default
        for account in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                for file in (try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: nil)) ?? []
                where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                    guard let data = try? Data(contentsOf: file),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let cli = json["cliSessionId"] as? String,
                          let host = json["sessionId"] as? String, isHostSessionId(host) else { continue }
                    cliIndex[cli] = host
                    fileCache[host] = file
                }
            }
        }
        return cliIndex[cliSessionId]
    }

    private static var cliIndex: [String: String] = [:]
    private static var cliIndexBuiltAt = Date.distantPast
    private static var cliMisses: Set<String> = []

    private static let lock = NSLock()
    private static var fileCache: [String: URL] = [:]

    /// The file for one conversation. The two folder levels above it are the
    /// account and organization, found once per id and kept.
    static func sessionFile(hostSessionId: String, root: URL = sessionsRoot) -> URL? {
        guard isHostSessionId(hostSessionId) else { return nil }
        lock.lock()
        let cached = fileCache[hostSessionId]
        lock.unlock()
        // (fileCache is also filled by hostSessionId(forCliSessionId:).)
        if let cached, FileManager.default.fileExists(atPath: cached.path) { return cached }

        let fm = FileManager.default
        let name = "\(hostSessionId).json"
        for account in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                let file = org.appendingPathComponent(name)
                if fm.fileExists(atPath: file.path) {
                    lock.lock()
                    fileCache[hostSessionId] = file
                    lock.unlock()
                    return file
                }
            }
        }
        return nil
    }
}
