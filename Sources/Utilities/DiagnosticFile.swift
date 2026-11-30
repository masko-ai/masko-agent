import Foundation

/// Append-only file helpers shared by the developer timeline, traffic capture
/// and breadcrumbs. Each caller keeps its own queue, file name and limits, so
/// the files on disk keep the names support tooling already reads. Every file
/// these helpers touch is made owner-only (0600), because diagnostics can name
/// apps, sessions or, for traffic capture, prompts.
enum DiagnosticFile {
    /// Appends `data` to `url`, first rotating `url` to `url.1` ... `url.N`
    /// when the append would push it past `maxBytes`. With no rotated copies
    /// the full file is dropped instead. A `maxBytes` of 0 means no limit.
    ///
    /// Performance: open, fstat, write, close. The timeline appends about
    /// three rows per agent event, and each row used to cost a stat, an
    /// existence check, an open, a seek, a write, a close and a chmod.
    static func append(_ data: Data, to url: URL, maxBytes: UInt64, rotatedCopies: Int) {
        let path = url.path
        var descriptor = openForAppending(path)
        if descriptor < 0 {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            descriptor = openForAppending(path)
        }
        guard descriptor >= 0 else { return }

        var info = stat()
        if fstat(descriptor, &info) == 0 {
            if maxBytes > 0, UInt64(info.st_size) + UInt64(data.count) > maxBytes {
                close(descriptor)
                rotate(url, rotatedCopies: rotatedCopies)
                descriptor = openForAppending(path)
                guard descriptor >= 0 else { return }
                fchmod(descriptor, 0o600)
            } else if info.st_mode & 0o777 != 0o600 {
                fchmod(descriptor, 0o600)
            }
        }
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0, errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
        close(descriptor)
    }

    private static func openForAppending(_ path: String) -> Int32 {
        open(path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
    }

    /// Makes every file in `directory` whose name starts with `prefix`
    /// owner-only, and deletes the ones not modified for `retentionDays`.
    static func prune(in directory: URL, prefix: String, retentionDays: Int, now: Date) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * 86_400)
        for file in files where file.lastPathComponent.hasPrefix(prefix) {
            secure(file)
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
                  let modified = values.contentModificationDate,
                  modified < cutoff else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func rotate(_ file: URL, rotatedCopies: Int) {
        let fileManager = FileManager.default
        guard rotatedCopies > 0 else {
            try? fileManager.removeItem(at: file)
            return
        }
        for index in stride(from: rotatedCopies, through: 1, by: -1) {
            let destination = file.appendingPathExtension("\(index)")
            if index == rotatedCopies {
                try? fileManager.removeItem(at: destination)
            }
            let source = index == 1 ? file : file.appendingPathExtension("\(index - 1)")
            guard fileManager.fileExists(atPath: source.path) else { continue }
            try? fileManager.moveItem(at: source, to: destination)
            secure(destination)
        }
    }

    private static func secure(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
