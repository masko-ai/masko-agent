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
    static func append(_ data: Data, to url: URL, maxBytes: UInt64, rotatedCopies: Int) {
        rotateIfNeeded(url, adding: UInt64(data.count), maxBytes: maxBytes, rotatedCopies: rotatedCopies)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? fileManager.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: url, options: [.atomic])
        }
        secure(url)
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

    private static func rotateIfNeeded(
        _ file: URL,
        adding bytes: UInt64,
        maxBytes: UInt64,
        rotatedCopies: Int
    ) {
        let fileManager = FileManager.default
        guard maxBytes > 0,
              let attributes = try? fileManager.attributesOfItem(atPath: file.path),
              let size = attributes[.size] as? NSNumber,
              size.uint64Value + bytes > maxBytes else { return }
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
