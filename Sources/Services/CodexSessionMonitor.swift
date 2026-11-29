import Foundation

/// Tails Codex session JSONL logs and maps them to `AgentEvent` for reuse in the existing pipeline.
final class CodexSessionMonitor {
    private static let maximumTrackedTranscriptCount = 512
    private enum BootstrapPurpose {
        case startup
        case resumedChange
    }

    static var defaultSessionsRoot: URL {
        let base: URL
        if let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"], !codexHome.isEmpty {
            base = URL(fileURLWithPath: codexHome)
        } else {
            base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        }
        return base.appendingPathComponent("sessions")
    }

    private let rootURL: URL
    private let bootstrapRecentWindow: TimeInterval
    private let bootstrapTailBytes: UInt64
    private let discoveryWindow: TimeInterval
    private let watcherFactory: (URL) -> any SessionFileChangeWatching

    private let tailer = SessionFileTailer()
    private var sessionContexts: [String: CodexSessionContext] = [:]
    private var watcher: (any SessionFileChangeWatching)?
    private var startedAt: Date?
    private var isBootstrapping = false
    private var deliveryGeneration: UInt64 = 0

    var isRunning: Bool { watcher != nil }

    var onEventReceived: ((AgentEvent) -> Void)?

    init(
        rootURL: URL = CodexSessionMonitor.defaultSessionsRoot,
        bootstrapRecentWindow: TimeInterval = 15 * 60,
        bootstrapTailBytes: UInt64 = 262_144,
        watcherFactory: @escaping (URL) -> any SessionFileChangeWatching = {
            SessionFileChangeWatcher(rootURL: $0)
        }
    ) {
        self.rootURL = rootURL
        self.bootstrapRecentWindow = bootstrapRecentWindow
        self.bootstrapTailBytes = bootstrapTailBytes
        self.discoveryWindow = max(bootstrapRecentWindow, 60 * 60)
        self.watcherFactory = watcherFactory
    }

    /// Starts watching. `bootstrapRecentFiles` replays the open turn of
    /// recently written transcripts on the first scan.
    func start(bootstrapRecentFiles: Bool = true) {
        guard !isRunning else { return }
        deliveryGeneration &+= 1
        startWatching(bootstrapRecentFiles: bootstrapRecentFiles)
    }

    func stop() {
        watcher?.stop()
        watcher = nil
        deliveryGeneration &+= 1
        tailer.stop()
        startedAt = nil
        sessionContexts.removeAll()
        isBootstrapping = false
    }

    private func startWatching(bootstrapRecentFiles: Bool) {
        guard watcher == nil else { return }
        startedAt = Date()
        let generation = deliveryGeneration
        tailer.setLineHandler { [weak self] line, fileURL in
            self?.processLine(
                line,
                fileURL: fileURL,
                generation: generation
            )
        }

        let watcher = watcherFactory(rootURL)
        watcher.onChange = { [weak self] change in
            self?.handleChange(
                change,
                bootstrapRecentFiles: bootstrapRecentFiles
            )
        }
        self.watcher = watcher
        do {
            try watcher.start()
        } catch {
            // The production watcher falls back to polling by itself, so
            // only a test watcher can fail here.
            SessionMonitorDiagnostics.log("Codex watcher failed to start: \(error.localizedDescription)")
            self.watcher = nil
            tailer.stop()
        }
    }

    private func handleChange(
        _ change: SessionFileChange,
        bootstrapRecentFiles: Bool
    ) {
        switch change {
        case .reconciliationRequired(let reason):
            let scanStarted = CFAbsoluteTimeGetCurrent()
            let files = discoverRecentlyChangedSessionFiles()
            reconcileFiles(
                files,
                bootstrapRecentFiles: reason == .startup && bootstrapRecentFiles,
                processAfterRegistration: reason != .startup,
                recoveryReason: reason
            )
            let elapsed = (CFAbsoluteTimeGetCurrent() - scanStarted) * 1_000
            #if DEBUG
            PerfProbe.record(
                reason == .startup ? .codexInitialScan : .sessionReconciliation,
                elapsed: elapsed,
                threshold: 25
            )
            #endif
            SessionMonitorDiagnostics.log(
                "Codex reconciliation \(reason.rawValue), files=\(files.count), durationMs=\(Int(elapsed))"
            )
        case .paths(let paths):
            if paths.contains(where: Self.isDirectoryOrMissing) {
                let files = discoverRecentlyChangedSessionFiles()
                reconcileFiles(
                    files,
                    bootstrapRecentFiles: false,
                    processAfterRegistration: true,
                    recoveryReason: nil
                )
                return
            }

            let files = paths.filter { Self.isSessionTranscript($0, root: rootURL) }
            for fileURL in files where !tailer.isTracking(fileURL) {
                let offset = registrationOffset(for: fileURL)
                prepareFile(
                    fileURL,
                    offset: offset,
                    bootstrapPurpose: offset == .end ? .resumedChange : nil
                )
            }
            tailer.processChangedFiles(Set(files))
        }
    }

    private func reconcileFiles(
        _ files: [URL],
        bootstrapRecentFiles: Bool,
        processAfterRegistration: Bool,
        recoveryReason: SessionFileReconciliationReason?
    ) {
        for fileURL in files where !tailer.isTracking(fileURL) {
            let offset = registrationOffset(for: fileURL)
            let bootstrapPurpose: BootstrapPurpose?
            if bootstrapRecentFiles {
                bootstrapPurpose = .startup
            } else if processAfterRegistration, offset == .end {
                bootstrapPurpose = .resumedChange
            } else {
                bootstrapPurpose = nil
            }
            prepareFile(
                fileURL,
                offset: offset,
                bootstrapPurpose: bootstrapPurpose
            )
        }
        tailer.reconcile(currentFiles: files) { [weak self] fileURL in
            self?.registrationOffset(for: fileURL) ?? .end
        }
        pruneSessionContexts(retaining: tailer.trackedFileURLs)
        if processAfterRegistration {
            if recoveryReason == .periodic {
                tailer.recoverPotentialChanges(Set(files))
            } else {
                tailer.processChangedFiles(Set(files))
            }
        }
    }

    private func prepareFile(
        _ fileURL: URL,
        offset: SessionFileRegistrationOffset,
        bootstrapPurpose: BootstrapPurpose?
    ) {
        let sessionId = CodexEventMapper.sessionId(fromFileURL: fileURL)
        if let sessionId, sessionContexts[sessionId] == nil {
            sessionContexts[sessionId] = CodexSessionContext(
                sessionId: sessionId,
                cwd: nil,
                source: nil,
                originator: nil
            )
        }

        if let firstLine = readFirstLine(of: fileURL, maxBytes: 131_072),
           let sessionId {
            let result = CodexEventMapper.parse(
                line: firstLine,
                fileURL: fileURL,
                context: sessionContexts[sessionId]
            )
            if let updated = result.context {
                mergeSessionContext(updated)
            }
        }

        guard offset == .end, let bootstrapPurpose else {
            tailer.register(fileURL, offset: offset)
            return
        }
        let snapshot = SessionFileTailer.readTailSnapshot(
            of: fileURL,
            maxBytes: bootstrapTailBytes
        )
        tailer.register(fileURL, offset: .absolute(snapshot.resumeOffset))
        if bootstrapPurpose == .resumedChange,
           snapshot.hasIncompleteFinalRecord {
            return
        }
        bootstrapRecentFile(
            fileURL: fileURL,
            purpose: bootstrapPurpose,
            lines: snapshot.lines
        )
    }

    private func processLine(
        _ line: String,
        fileURL: URL,
        generation: UInt64
    ) {
        guard deliveryGeneration == generation else { return }
        let sessionId = CodexEventMapper.sessionId(fromFileURL: fileURL)
        let context = sessionId.flatMap { sessionContexts[$0] }
        let result = CodexEventMapper.parse(line: line, fileURL: fileURL, context: context)
        if let updated = result.context {
            mergeSessionContext(updated)
        }

        for event in result.events where !isTransientBootstrapEvent(event) {
            Task { @MainActor [weak self] in
                guard let self, self.deliveryGeneration == generation else { return }
                self.onEventReceived?(event)
            }
        }
    }

    private func bootstrapRecentFile(
        fileURL: URL,
        purpose: BootstrapPurpose,
        lines: [String]
    ) {
        let modifiedAt = contentModificationDate(of: fileURL)
        guard Date().timeIntervalSince(modifiedAt) <= bootstrapRecentWindow else { return }
        guard !lines.isEmpty else { return }

        let sessionId = CodexEventMapper.sessionId(fromFileURL: fileURL)
        var scanContext = sessionId.flatMap { sessionContexts[$0] }
        var lastTerminalIndex: Int?
        var lastActiveIndex: Int?
        isBootstrapping = true
        defer { isBootstrapping = false }

        for (index, line) in lines.enumerated() {
            let result = CodexEventMapper.parse(line: line, fileURL: fileURL, context: scanContext)
            if let updated = result.context {
                scanContext = scanContext?.merged(with: updated) ?? updated
            }
            if result.events.contains(where: isTerminalBootstrapEvent) {
                lastTerminalIndex = index
            }
            if result.events.contains(where: Self.isActiveBootstrapEvent) {
                lastActiveIndex = index
            }
        }
        if let scanContext { mergeSessionContext(scanContext) }

        let startIndex: Int
        switch purpose {
        case .startup:
            if let lastTerminalIndex {
                startIndex = lastTerminalIndex + 1
            } else {
                startIndex = lastActiveIndex ?? 0
            }
        case .resumedChange:
            if let lastTerminalIndex,
               lastActiveIndex == nil || lastActiveIndex! < lastTerminalIndex {
                // The file event may itself be the terminal record that the
                // monitor was not tracking yet. Replaying only that bounded
                // terminal state closes the session without replaying history.
                startIndex = lastTerminalIndex
            } else if let lastTerminalIndex {
                startIndex = lastTerminalIndex + 1
            } else {
                startIndex = lastActiveIndex ?? max(0, lines.count - 1)
            }
        }
        guard startIndex < lines.count else { return }
        for line in lines.dropFirst(startIndex) {
            processLine(
                line,
                fileURL: fileURL,
                generation: deliveryGeneration
            )
        }
    }

    private static func isActiveBootstrapEvent(_ event: AgentEvent) -> Bool {
        switch event.eventType {
        case .sessionStart, .userPromptSubmit, .preToolUse, .postToolUse,
             .postToolUseFailure, .permissionRequest, .preCompact, .postCompact:
            true
        default:
            false
        }
    }

    private func mergeSessionContext(_ updated: CodexSessionContext) {
        if let existing = sessionContexts[updated.sessionId] {
            sessionContexts[updated.sessionId] = existing.merged(with: updated)
        } else {
            sessionContexts[updated.sessionId] = updated
        }
    }

    private func registrationOffset(for fileURL: URL) -> SessionFileRegistrationOffset {
        guard let startedAt else { return .end }
        if let createdAt = contentCreationDate(of: fileURL), createdAt < startedAt {
            return .end
        }
        return contentModificationDate(of: fileURL) < startedAt ? .end : .beginning
    }

    private func pruneSessionContexts(retaining files: Set<URL>) {
        let retainedSessionIds = Set(files.compactMap { CodexEventMapper.sessionId(fromFileURL: $0) })
        sessionContexts = sessionContexts.filter { retainedSessionIds.contains($0.key) }
    }

    private func discoverRecentlyChangedSessionFiles() -> [URL] {
        let cutoff = Date().addingTimeInterval(-discoveryWindow)
        let candidateDirectories = recentSessionDateDirectories(since: cutoff)

        var urls: [URL] = []
        for directory in candidateDirectories {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for fileURL in files where fileURL.pathExtension == "jsonl" && AgentFileAccess.isPlainFile(fileURL) {
                guard contentModificationDate(of: fileURL) >= cutoff else { continue }
                urls.append(fileURL)
            }
        }
        return Array(
            urls.sorted {
                let lhsDate = contentModificationDate(of: $0)
                let rhsDate = contentModificationDate(of: $1)
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                return $0.path < $1.path
            }.prefix(Self.maximumTrackedTranscriptCount)
        )
    }

    private func recentSessionDateDirectories(since cutoff: Date) -> [URL] {
        guard let yearDirs = try? FileManager.default.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var dayDirs: [URL] = []
        for yearDir in yearDirs where isDirectory(yearDir) {
            guard let monthDirs = try? FileManager.default.contentsOfDirectory(
                at: yearDir,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for monthDir in monthDirs where isDirectory(monthDir) {
                guard let days = try? FileManager.default.contentsOfDirectory(
                    at: monthDir,
                    includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for dayDir in days where isDirectory(dayDir) {
                    dayDirs.append(dayDir)
                }
            }
        }
        return dayDirs
    }

    private func isTransientBootstrapEvent(_ event: AgentEvent) -> Bool {
        guard isBootstrapping else { return false }
        switch event.eventType {
        case .preCompact, .permissionRequest, .preToolUse, .postToolUse, .postToolUseFailure:
            return true
        default:
            return false
        }
    }

    private func isTerminalBootstrapEvent(_ event: AgentEvent) -> Bool {
        guard isBootstrapping else { return false }
        switch event.eventType {
        case .stop, .stopFailure, .sessionEnd, .taskCompleted:
            return true
        default:
            return false
        }
    }

    private func contentModificationDate(of url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate ?? .distantPast
    }

    private func contentCreationDate(of url: URL) -> Date? {
        let values = try? url.resourceValues(forKeys: [.creationDateKey])
        return values?.creationDate
    }

    /// A date folder below the sessions root. Symlinked folders are skipped
    /// so the walk never leaves the root.
    private func isDirectory(_ url: URL) -> Bool {
        AgentFileAccess.isPlainDirectory(url)
    }

    private func readFirstLine(of fileURL: URL, maxBytes: Int) -> String? {
        guard let handle = AgentFileAccess.openNoFollow(fileURL) else { return nil }
        defer { handle.closeFile() }
        let data = handle.readData(ofLength: maxBytes)
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return nil }
        return text.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isDirectoryOrMissing(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            || !FileManager.default.fileExists(atPath: url.path)
    }

    private static func isSessionTranscript(_ url: URL, root: URL) -> Bool {
        let file = url.standardizedFileURL
        let normalizedRoot = root.standardizedFileURL
        guard file.pathExtension == "jsonl",
              file.path.hasPrefix(normalizedRoot.path + "/") else { return false }
        let relative = String(file.path.dropFirst(normalizedRoot.path.count + 1))
        return relative.split(separator: "/").count == 4
    }
}
