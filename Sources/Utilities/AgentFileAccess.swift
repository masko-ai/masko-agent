import Darwin
import Foundation

/// Safe reads of files whose paths come from agents: transcript and plan
/// paths in hook payloads, and files found while walking agent folders.
///
/// Paths in agent payloads are not trusted. A payload could name
/// `/etc/...`, a `..` path that leaves the agent folder, or a symlink inside
/// the agent folder that points elsewhere. Every read therefore:
/// - opens with `O_NOFOLLOW`, so a symlink as the last component is refused
///   (this also closes the swap-after-check race),
/// - requires a regular file (no FIFOs, devices or directories),
/// - for ``openTrusted(path:allowedRoots:)``, checks the real path of the
///   opened descriptor (`F_GETPATH`) against the real paths of the allowed
///   roots, so `..` and symlinked parent folders cannot escape.
///
/// Symlinked roots (for example `~/.claude` managed by a dotfiles tool)
/// keep working because roots are compared by their real path.
///
/// Performance: one `open`, one `fstat` and one `fcntl` per read, plus a
/// `realpath` per root; sub-millisecond, no caching.
enum AgentFileAccess {
    /// Open `path` for reading when it is an absolute path to a regular
    /// file that lies inside one of `allowedRoots`.
    static func openTrusted(path: String, allowedRoots: [String]) -> FileHandle? {
        guard path.hasPrefix("/") else { return nil }
        let roots = allowedRoots.compactMap(realPath)
        guard !roots.isEmpty else { return nil }
        guard let fd = openRegularFile(path) else { return nil }
        guard let opened = descriptorPath(fd),
              roots.contains(where: { isPath(opened, inside: $0) }) else {
            close(fd)
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// Read at most `maxBytes` from the start of a trusted file.
    static func readTrusted(path: String, allowedRoots: [String], maxBytes: Int) -> Data? {
        guard let handle = openTrusted(path: path, allowedRoots: allowedRoots) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: maxBytes) ?? Data()
    }

    /// Open a file found by walking a trusted folder. The folder walk
    /// already keeps the path inside the root, so only the last component
    /// is checked: it must be a regular file and not a symlink.
    static func openNoFollow(_ url: URL) -> FileHandle? {
        guard let fd = openRegularFile(url.path) else { return nil }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// Read at most `maxBytes` from the start of a file opened with
    /// ``openNoFollow(_:)``.
    static func readNoFollow(_ url: URL, maxBytes: Int) -> Data? {
        guard let handle = openNoFollow(url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: maxBytes) ?? Data()
    }

    /// True for a regular file that is not a symlink (`lstat`).
    static func isPlainFile(_ url: URL) -> Bool {
        fileType(url) == S_IFREG
    }

    /// True for a directory that is not a symlink (`lstat`).
    static func isPlainDirectory(_ url: URL) -> Bool {
        fileType(url) == S_IFDIR
    }

    /// `realpath(3)` of `path`, or nil when it does not exist.
    static func realPath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// True when `path` equals `root` or lies below it. Both must already be
    /// real paths.
    static func isPath(_ path: String, inside root: String) -> Bool {
        let base = root.hasSuffix("/") ? String(root.dropLast()) : root
        return path == base || path.hasPrefix(base + "/")
    }

    // MARK: - Agent folders

    /// Folders that hold Claude Code transcripts: `<configDir>/projects` of
    /// every registered Claude account.
    static var claudeProjectRoots: [String] {
        ClaudeAccountRegistry.allAccounts.map { $0.configDir + "/projects" }
    }

    /// Folders that hold transcripts Masko reads for token counts: Claude
    /// accounts and Hermes.
    static var tokenTranscriptRoots: [String] {
        claudeProjectRoots + [NSHomeDirectory() + "/.hermes"]
    }

    // MARK: - Private

    private static func fileType(_ url: URL) -> mode_t? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }

    /// `open` with `O_NOFOLLOW` and `O_NONBLOCK` (so a FIFO cannot block the
    /// caller), then require a regular file and clear `O_NONBLOCK`.
    private static func openRegularFile(_ path: String) -> Int32? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            return nil
        }
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
        }
        return fd
    }

    private static func descriptorPath(_ fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let result = buffer.withUnsafeMutableBytes { raw in
            fcntl(fd, F_GETPATH, raw.baseAddress!)
        }
        guard result != -1 else { return nil }
        return String(cString: buffer)
    }
}
