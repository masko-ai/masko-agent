import Foundation

enum SessionFileRegistrationOffset: Equatable, Sendable {
    case beginning
    case end
    case absolute(UInt64)
}

struct SessionFileTailSnapshot: Equatable {
    let lines: [String]
    /// First byte that has not been consumed as a complete JSONL record.
    let resumeOffset: UInt64
    /// True when bytes after ``resumeOffset`` belong to a record that has not
    /// received its terminating newline yet.
    let hasIncompleteFinalRecord: Bool
}

/// Byte-safe incremental JSONL tailer. The session monitors call it with the
/// paths their file watcher reports changed, or with every tracked file on a
/// reconciliation scan.
final class SessionFileTailer {
    private struct TrackedFile {
        var offset: UInt64
        var identity: UInt64
        var verificationBytes: Data
        let replacementOffset: SessionFileRegistrationOffset
    }

    typealias LineHandler = (_ line: String, _ fileURL: URL) -> Void

    private var trackedFiles: [String: TrackedFile] = [:]
    private var onLine: LineHandler?

    var trackedFileCount: Int { trackedFiles.count }
    var trackedFileURLs: Set<URL> {
        Set(trackedFiles.keys.map { URL(fileURLWithPath: $0) })
    }

    func isTracking(_ fileURL: URL) -> Bool {
        trackedFiles[fileURL.standardizedFileURL.path] != nil
    }

    init(onLine: LineHandler? = nil) {
        self.onLine = onLine
    }

    func setLineHandler(_ onLine: @escaping LineHandler) {
        self.onLine = onLine
    }

    func register(_ fileURL: URL, offset registration: SessionFileRegistrationOffset) {
        let path = fileURL.standardizedFileURL.path
        guard let attributes = fileAttributes(fileURL) else { return }
        let offset: UInt64
        let replacementOffset: SessionFileRegistrationOffset
        switch registration {
        case .beginning:
            offset = 0
            replacementOffset = .beginning
        case .end:
            offset = attributes.size
            replacementOffset = .end
        case .absolute(let requested):
            offset = min(requested, attributes.size)
            replacementOffset = .end
        }
        trackedFiles[path] = TrackedFile(
            offset: offset,
            identity: attributes.identity,
            verificationBytes: verificationBytes(fileURL, endingAt: offset),
            replacementOffset: replacementOffset
        )
    }

    /// Reads a bounded tail without starting mid-record or consuming an
    /// unterminated final record. The returned offset lets event monitoring
    /// replay the partial record after its terminating newline arrives.
    static func readTailSnapshot(of fileURL: URL, maxBytes: UInt64) -> SessionFileTailSnapshot {
        guard maxBytes > 0,
              let handle = AgentFileAccess.openNoFollow(fileURL) else {
            return SessionFileTailSnapshot(
                lines: [],
                resumeOffset: 0,
                hasIncompleteFinalRecord: false
            )
        }
        defer { try? handle.close() }

        let size = (try? handle.seekToEnd()) ?? 0
        let readSize = min(size, maxBytes)
        let readStart = size - readSize
        try? handle.seek(toOffset: readStart)
        let data = (try? handle.readToEnd()) ?? Data()
        guard !data.isEmpty else {
            return SessionFileTailSnapshot(
                lines: [],
                resumeOffset: size,
                hasIncompleteFinalRecord: false
            )
        }

        var lineStart = data.startIndex
        if readStart > 0 {
            guard let firstNewline = data.firstIndex(of: 0x0A) else {
                // No bounded line boundary is available. Drop this oversized
                // record, but leave future records aligned after its newline.
                return SessionFileTailSnapshot(
                    lines: [],
                    resumeOffset: size,
                    hasIncompleteFinalRecord: true
                )
            }
            lineStart = data.index(after: firstNewline)
        }

        var lines: [String] = []
        var resumeOffset = readStart + UInt64(data.distance(from: data.startIndex, to: lineStart))
        for index in data.indices where index >= lineStart && data[index] == 0x0A {
            let nextLineStart = data.index(after: index)
            let bytes = data[lineStart..<index]
            if !bytes.isEmpty,
               let decoded = String(data: Data(bytes), encoding: .utf8) {
                let line = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                if !line.isEmpty { lines.append(line) }
            }
            lineStart = nextLineStart
            resumeOffset = readStart + UInt64(data.distance(from: data.startIndex, to: nextLineStart))
        }

        return SessionFileTailSnapshot(
            lines: lines,
            resumeOffset: resumeOffset,
            hasIncompleteFinalRecord: lineStart < data.endIndex
        )
    }

    func processChangedFiles(_ fileURLs: Set<URL>) {
        for fileURL in fileURLs.sorted(by: { $0.path < $1.path }) {
            let path = fileURL.standardizedFileURL.path
            guard trackedFiles[path] != nil else { continue }
            processAppendedData(
                for: fileURL.standardizedFileURL,
                verifySameSizeContent: true
            )
        }
    }

    /// Recovery scans have no evidence that an unchanged-size file was
    /// rewritten. Avoid opening and rereading every idle tracked transcript;
    /// inode, shrink, and growth checks still recover normal replacement,
    /// truncation, and missed append cases.
    func recoverPotentialChanges(_ fileURLs: Set<URL>) {
        for fileURL in fileURLs.sorted(by: { $0.path < $1.path }) {
            let path = fileURL.standardizedFileURL.path
            guard trackedFiles[path] != nil else { continue }
            processAppendedData(
                for: fileURL.standardizedFileURL,
                verifySameSizeContent: false
            )
        }
    }

    func reconcile(
        currentFiles: [URL],
        registration: (URL) -> SessionFileRegistrationOffset
    ) {
        let normalized = currentFiles.map(\.standardizedFileURL)
        let currentPaths = Set(normalized.map(\.path))
        for path in trackedFiles.keys where !currentPaths.contains(path) {
            trackedFiles.removeValue(forKey: path)
        }

        for fileURL in normalized {
            let path = fileURL.path
            if trackedFiles[path] == nil {
                register(fileURL, offset: registration(fileURL))
            } else {
                refreshIdentityIfReplaced(fileURL)
            }
        }
    }

    func stop() {
        trackedFiles.removeAll()
        onLine = nil
    }

    private func processAppendedData(
        for fileURL: URL,
        verifySameSizeContent: Bool
    ) {
        let path = fileURL.path
        guard var tracked = trackedFiles[path],
              let attributes = fileAttributes(fileURL) else {
            trackedFiles.removeValue(forKey: path)
            return
        }

        if attributes.identity != tracked.identity {
            tracked.identity = attributes.identity
            tracked.offset = tracked.replacementOffset == .end ? attributes.size : 0
            tracked.verificationBytes = verificationBytes(fileURL, endingAt: tracked.offset)
        } else if attributes.size < tracked.offset {
            tracked.offset = 0
            tracked.verificationBytes = Data()
        } else if !tracked.verificationBytes.isEmpty,
                  (attributes.size != tracked.offset || verifySameSizeContent),
                  verificationBytes(fileURL, endingAt: tracked.offset) != tracked.verificationBytes {
            // The inode survived, but bytes before the stored offset changed.
            // This catches truncate-and-rewrite even when the replacement grew
            // beyond the previous size before FSEvents delivered the change.
            tracked.offset = 0
            tracked.verificationBytes = Data()
        }

        guard attributes.size > tracked.offset else {
            trackedFiles[path] = tracked
            return
        }
        guard let handle = AgentFileAccess.openNoFollow(fileURL) else { return }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: tracked.offset)
        } catch {
            trackedFiles[path] = tracked
            return
        }

        let data = (try? handle.readToEnd()) ?? Data()
        guard !data.isEmpty else {
            trackedFiles[path] = tracked
            return
        }

        var completeByteCount = 0
        var lineStart = data.startIndex
        var decodedLines: [String] = []
        for index in Self.newlineIndices(in: data) {
            let lineBytes = data[lineStart..<index]
            let nextLineStart = data.index(after: index)
            guard !lineBytes.isEmpty else {
                completeByteCount = data.distance(from: data.startIndex, to: nextLineStart)
                lineStart = nextLineStart
                continue
            }
            guard let decoded = String(data: Data(lineBytes), encoding: .utf8) else {
                // A newline terminates the record, so invalid UTF-8 before it
                // cannot be completed by a later append. Drop only that record
                // and keep scanning so one corrupt line cannot wedge every
                // subsequent lifecycle event in the transcript.
                completeByteCount = data.distance(from: data.startIndex, to: nextLineStart)
                lineStart = nextLineStart
                SessionMonitorDiagnostics.log("skipped malformed UTF-8 session record")
                continue
            }
            completeByteCount = data.distance(from: data.startIndex, to: nextLineStart)
            lineStart = nextLineStart
            let line = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { decodedLines.append(line) }
        }

        guard completeByteCount > 0 else {
            trackedFiles[path] = tracked
            return
        }
        tracked.offset += UInt64(completeByteCount)
        tracked.verificationBytes = verificationBytes(fileURL, endingAt: tracked.offset)
        trackedFiles[path] = tracked
        for line in decodedLines { onLine?(line, fileURL) }
    }

    /// The indices of every newline byte in `data`, in order.
    ///
    /// Performance: memchr over the bytes. Agents append large transcript
    /// lines (tool output), and a byte-by-byte loop over `Data` was most of
    /// the tailer's CPU while an agent worked.
    static func newlineIndices(in data: Data) -> [Data.Index] {
        data.withUnsafeBytes { raw -> [Data.Index] in
            guard let base = raw.baseAddress else { return [] }
            var indices: [Data.Index] = []
            var offset = 0
            while offset < raw.count, let hit = memchr(base + offset, 0x0A, raw.count - offset) {
                let position = base.distance(to: UnsafeRawPointer(hit))
                indices.append(data.startIndex + position)
                offset = position + 1
            }
            return indices
        }
    }

    private func refreshIdentityIfReplaced(_ fileURL: URL) {
        let path = fileURL.path
        guard var tracked = trackedFiles[path],
              let attributes = fileAttributes(fileURL),
              attributes.identity != tracked.identity else { return }
        tracked.identity = attributes.identity
        tracked.offset = tracked.replacementOffset == .end ? attributes.size : 0
        tracked.verificationBytes = verificationBytes(fileURL, endingAt: tracked.offset)
        trackedFiles[path] = tracked
    }

    private func fileAttributes(_ fileURL: URL) -> (size: UInt64, identity: UInt64)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let identity = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else {
            return nil
        }
        return (size, identity)
    }

    private func verificationBytes(_ fileURL: URL, endingAt offset: UInt64) -> Data {
        guard offset > 0,
              let handle = AgentFileAccess.openNoFollow(fileURL) else { return Data() }
        defer { try? handle.close() }
        let length = min(offset, 64)
        do {
            try handle.seek(toOffset: offset - length)
            return try handle.read(upToCount: Int(length)) ?? Data()
        } catch {
            return Data()
        }
    }
}
