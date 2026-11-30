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
    ///
    /// Blocks for the whole scan (hundreds of ms on a busy Mac): call it off
    /// the main thread, or use `hostSessionIdWithoutWaiting`.
    static func hostSessionId(forCliSessionId cliSessionId: String, root: URL = sessionsRoot) -> String? {
        lock.lock()
        if let known = cliIndex[cliSessionId] {
            lock.unlock()
            return known
        }
        // A session not found once (Claude Code in a terminal) is never
        // looked up again: each scan reads every file of the app's folder.
        guard !cliMisses.contains(cliSessionId),
              Date().timeIntervalSince(cliIndexBuiltAt) > 60 else {
            lock.unlock()
            return nil
        }
        cliIndexBuiltAt = Date()
        var cache = scannedFiles
        lock.unlock()

        // The lock is not held while the files are read: `sessionFile` takes
        // it on the main thread. A second scan cannot start meanwhile, since
        // `cliIndexBuiltAt` was set above.
        let entries = sessionIds(in: root, reusing: &cache)

        lock.lock()
        defer { lock.unlock() }
        scannedFiles = cache
        for entry in entries {
            cliIndex[entry.cli] = entry.host
            fileCache[entry.host] = entry.file
        }
        if cliIndex[cliSessionId] == nil { cliMisses.insert(cliSessionId) }
        return cliIndex[cliSessionId]
    }

    /// `hostSessionId(forCliSessionId:)` without waiting: the id when an
    /// earlier scan found it, else nil, and a due scan runs on a background
    /// queue and hands a found id to `found` on the main queue.
    ///
    /// Performance: a terminal Claude Code session's first event used to
    /// run the scan on the main thread, freezing the mascot.
    static func hostSessionIdWithoutWaiting(
        forCliSessionId cliSessionId: String,
        root: URL = sessionsRoot,
        found: @escaping (String) -> Void
    ) -> String? {
        lock.lock()
        let known = cliIndex[cliSessionId]
        let missed = cliMisses.contains(cliSessionId)
        lock.unlock()
        if let known { return known }
        guard !missed else { return nil }
        scanQueue.async {
            guard let host = hostSessionId(forCliSessionId: cliSessionId, root: root) else { return }
            DispatchQueue.main.async { found(host) }
        }
        return nil
    }

    private static let scanQueue = DispatchQueue(label: "ai.masko.agent.claude-desktop-scan", qos: .utility)

    /// The ids of a conversation file: what one scan learns from it.
    struct SessionIds: Equatable {
        let cli: String
        let host: String
        let file: URL
    }

    /// What a scan kept from one file, valid while the file is unchanged.
    struct ScannedFile {
        fileprivate let identity: FileIdentity
        fileprivate let ids: SessionIds?
    }

    fileprivate struct FileIdentity: Equatable {
        let device: Int32
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
    }

    /// The ids of every `local_*.json` file under `root/<account>/<org>/`,
    /// in folder order, so a later file wins a repeated id as before.
    ///
    /// Performance: the files are about 160 KB each (450 files, 74 MB on a
    /// busy Mac) and the scan ran on the main thread, freezing the mascot
    /// for about 0.75 s when a terminal Claude Code session started. Files
    /// are now parsed on all cores, and a file whose inode, size and
    /// modification time did not change since the last scan is not read
    /// again.
    static func sessionIds(in root: URL, reusing cache: inout [String: ScannedFile]) -> [SessionIds] {
        let fm = FileManager.default
        var files: [URL] = []
        for account in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                for file in (try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: nil)) ?? []
                where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                    files.append(file)
                }
            }
        }

        let identities = files.map(fileIdentity)
        var results = [SessionIds?](repeating: nil, count: files.count)
        var toParse: [Int] = []
        for index in files.indices {
            if let identity = identities[index],
               let kept = cache[files[index].path], kept.identity == identity {
                results[index] = kept.ids
            } else {
                toParse.append(index)
            }
        }
        results.withUnsafeMutableBufferPointer { slots in
            let slots = slots
            DispatchQueue.concurrentPerform(iterations: toParse.count) { position in
                let index = toParse[position]
                slots[index] = parseSessionIds(files[index])
            }
        }

        var kept: [String: ScannedFile] = [:]
        for index in files.indices {
            guard let identity = identities[index] else { continue }
            kept[files[index].path] = ScannedFile(identity: identity, ids: results[index])
        }
        cache = kept
        return results.compactMap { $0 }
    }

    private static func parseSessionIds(_ file: URL) -> SessionIds? {
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cli = json["cliSessionId"] as? String,
              let host = json["sessionId"] as? String, isHostSessionId(host) else { return nil }
        return SessionIds(cli: cli, host: host, file: file)
    }

    private static func fileIdentity(_ file: URL) -> FileIdentity? {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return nil }
        return FileIdentity(
            device: info.st_dev,
            inode: info.st_ino,
            size: info.st_size,
            modifiedSeconds: info.st_mtimespec.tv_sec,
            modifiedNanoseconds: info.st_mtimespec.tv_nsec
        )
    }

    private static var cliIndex: [String: String] = [:]
    private static var cliIndexBuiltAt = Date.distantPast
    private static var cliMisses: Set<String> = []
    private static var scannedFiles: [String: ScannedFile] = [:]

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
