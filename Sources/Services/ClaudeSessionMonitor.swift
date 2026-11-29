import Foundation

/// Tails Claude Code transcript JSONL as a source of truth for session
/// liveness, idle detection, token usage, and live subagent count - the
/// signals that hooks deliver fast but unreliably (a missed `Stop` leaves
/// the mascot stuck "working" and loses a session's tokens).
///
/// Design: hooks stay the low-latency fast path (handled by
/// `ClaudeCodeSource`); this monitor is the correctness layer that observes
/// what Claude actually wrote to disk. It does NOT itself record tokens -
/// `TokenLedger` owns the persisted, restart-safe, idempotent token parse;
/// this monitor only *triggers* a ledger read when transcript bytes arrive and derives
/// idle/subagent state.
///
/// Transcript layout (verified):
///   ~/.claude/projects/<encoded-cwd>/<sessionId>.jsonl                 (main)
///   ~/.claude/projects/<encoded-cwd>/<sessionId>/subagents/agent-*.jsonl
/// `<encoded-cwd>` is the absolute cwd with `/` replaced by `-`.
final class ClaudeSessionMonitor {
    private enum BootstrapPurpose {
        case startup
        case resumedChange
    }

    private static let bootstrapTailBytes: UInt64 = 262_144
    private static let maximumTrackedTranscriptCount = 512

    static var defaultProjectsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude")
            .appendingPathComponent("projects")
    }

    private let rootURL: URL
    private let discoveryWindow: TimeInterval
    private let dateProvider: () -> Date
    private let watcherFactory: (URL) -> any SessionFileChangeWatching
    private let tailer = SessionFileTailer()
    private var watcher: (any SessionFileChangeWatching)?
    private var startedAt: Date?
    private var deliveryGeneration: UInt64 = 0

    private struct SemanticState {
        var transcriptPaths: [String: String] = [:]
        var sessionCwds: [String: String] = [:]
        var turnActiveBySession: [String: Bool] = [:]
    }

    private var primaryState = SemanticState()

    /// sessionId -> main transcript path / cwd, captured from observed lines.
    /// Per-session turn state: true between a turn-start signal (user prompt /
    /// tool work) and a turn-end signal (end_turn / turn_duration). Drives the
    /// rising-edge emission of synthesized UserPromptSubmit / Stop events.
    /// On a durable close the entry is set to `false` (not removed) so the
    /// idempotent-close guard keeps working; every per-session dictionary here
    /// is cleared together in `stop()`.

    // MARK: - Output signals (single responsibility each)

    /// Emits an `AgentEvent` synthesized from the transcript - today a
    /// `Stop`-shaped event on the rising edge of turn-completion, so a missed
    /// `Stop` hook still releases the mascot. The owner forwards these through
    /// the SAME connector fan-out the real hooks use (`ClaudeCodeSource.onEvent`
    /// -> registry -> `AgentSystemApp.handle`), so every Claude side effect
    /// runs - session phase AND the `.working` mascot behavior clear - not just
    /// the phase. Named to match `CodexSessionMonitor.onEventReceived`, the
    /// sibling that feeds `CodexSource` the same way.
    var onEventReceived: ((AgentEvent) -> Void)?

    /// New bytes are available in this session's transcript. The owner asks
    /// `TokenLedger` to read it; the ledger's persisted byte offset makes the
    /// read idempotent whether triggered here or by the `Stop` hook.
    var onTranscriptReadable: ((_ path: String, _ sessionId: String, _ cwd: String?) -> Void)?

    var isRunning: Bool { watcher != nil }
    var trackedTranscriptCount: Int { tailer.trackedFileCount }

    init(
        rootURL: URL = ClaudeSessionMonitor.defaultProjectsRoot,
        discoveryWindow: TimeInterval = 60 * 60,
        dateProvider: @escaping () -> Date = Date.init,
        watcherFactory: @escaping (URL) -> any SessionFileChangeWatching = {
            SessionFileChangeWatcher(rootURL: $0)
        }
    ) {
        self.rootURL = rootURL
        self.discoveryWindow = discoveryWindow
        self.dateProvider = dateProvider
        self.watcherFactory = watcherFactory
    }

    func start() {
        guard !isRunning else { return }
        deliveryGeneration &+= 1
        startWatching()
    }

    func stop() {
        watcher?.stop()
        watcher = nil
        deliveryGeneration &+= 1
        tailer.stop()
        startedAt = nil
        primaryState = SemanticState()
    }

    private func startWatching() {
        startedAt = dateProvider()
        let generation = deliveryGeneration
        tailer.setLineHandler { [weak self] line, fileURL in
            self?.enqueueLines(
                [line],
                fileURL: fileURL,
                generation: generation
            )
        }
        let watcher = watcherFactory(rootURL)
        watcher.onChange = { [weak self] change in
            self?.handleFileChange(change)
        }
        self.watcher = watcher
        do {
            try watcher.start()
        } catch {
            // The production watcher falls back to polling by itself, so
            // only a test watcher can fail here.
            SessionMonitorDiagnostics.log("Claude watcher failed to start: \(error.localizedDescription)")
            self.watcher = nil
            tailer.stop()
        }
    }

    private func handleFileChange(_ change: SessionFileChange) {
        switch change {
        case .reconciliationRequired(let reason):
            let scanStarted = CFAbsoluteTimeGetCurrent()
            let files = discoverRelevantTranscripts()
            let elapsed = (CFAbsoluteTimeGetCurrent() - scanStarted) * 1_000
            #if DEBUG
            PerfProbe.record(
                reason == .startup ? .claudeInitialScan : .sessionReconciliation,
                elapsed: elapsed,
                threshold: 25
            )
            #endif
            for fileURL in files where !tailer.isTracking(fileURL) {
                let offset = reason == .startup
                    ? SessionFileRegistrationOffset.end
                    : Self.registrationOffset(fileURL, startedAt: startedAt)
                let purpose: BootstrapPurpose? = reason == .startup
                    ? .startup
                    : (offset == .end ? .resumedChange : nil)
                prepareFile(
                    fileURL,
                    offset: offset,
                    bootstrapPurpose: purpose
                )
            }
            tailer.reconcile(currentFiles: files) { fileURL in
                Self.registrationOffset(fileURL, startedAt: startedAt)
            }
            pruneSemanticState(retaining: tailer.trackedFileURLs, state: &primaryState)
            if reason != .startup {
                if reason == .periodic {
                    tailer.recoverPotentialChanges(Set(files))
                } else {
                    tailer.processChangedFiles(Set(files))
                }
            }
            SessionMonitorDiagnostics.log(
                "Claude reconciliation \(reason.rawValue), files=\(files.count), durationMs=\(Int(elapsed))"
            )
        case .paths(let paths):
            if paths.contains(where: { Self.isDirectoryPath($0) }) {
                let files = discoverRelevantTranscripts()
                for fileURL in files where !tailer.isTracking(fileURL) {
                    let offset = Self.registrationOffset(fileURL, startedAt: startedAt)
                    prepareFile(
                        fileURL,
                        offset: offset,
                        bootstrapPurpose: offset == .end ? .resumedChange : nil
                    )
                }
                tailer.reconcile(currentFiles: files) { fileURL in
                    Self.registrationOffset(fileURL, startedAt: startedAt)
                }
                pruneSemanticState(retaining: tailer.trackedFileURLs, state: &primaryState)
                tailer.processChangedFiles(Set(files))
                return
            }
            let files = paths.filter { Self.isMainTranscript($0, root: rootURL) }
            for fileURL in files where !tailer.isTracking(fileURL) {
                let offset = Self.registrationOffset(fileURL, startedAt: startedAt)
                prepareFile(
                    fileURL,
                    offset: offset,
                    bootstrapPurpose: offset == .end ? .resumedChange : nil
                )
            }
            tailer.processChangedFiles(Set(files))
        }
    }

    private func prepareFile(
        _ fileURL: URL,
        offset: SessionFileRegistrationOffset,
        bootstrapPurpose: BootstrapPurpose?
    ) {
        guard offset == .end, let bootstrapPurpose else {
            tailer.register(fileURL, offset: offset)
            return
        }
        let snapshot = SessionFileTailer.readTailSnapshot(
            of: fileURL,
            maxBytes: Self.bootstrapTailBytes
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

    private func bootstrapRecentFile(
        fileURL: URL,
        purpose: BootstrapPurpose,
        lines: [String]
    ) {
        guard !lines.isEmpty else { return }

        var lastCloseIndex: Int?
        var lastActiveIndex: Int?
        for (index, line) in lines.enumerated() {
            switch turnSignal(for: line) {
            case .close:
                lastCloseIndex = index
            case .open, .keepOpen:
                lastActiveIndex = index
            case .none:
                break
            }
        }

        let startIndex: Int
        switch purpose {
        case .startup:
            if let lastCloseIndex {
                startIndex = lastCloseIndex + 1
            } else {
                startIndex = lastActiveIndex ?? lines.count
            }
        case .resumedChange:
            if let lastCloseIndex,
               lastActiveIndex == nil || lastActiveIndex! < lastCloseIndex {
                startIndex = lastCloseIndex
            } else if let lastCloseIndex {
                startIndex = lastCloseIndex + 1
            } else {
                startIndex = lastActiveIndex ?? max(0, lines.count - 1)
            }
        }
        guard startIndex < lines.count else { return }
        enqueueLines(
            Array(lines.dropFirst(startIndex)),
            fileURL: fileURL,
            generation: deliveryGeneration
        )
    }

    private func enqueueLines(
        _ lines: [String],
        fileURL: URL,
        generation: UInt64
    ) {
        Task { @MainActor [weak self] in
            guard let self, self.deliveryGeneration == generation else { return }
            for line in lines {
                self.handleLine(line, fileURL: fileURL, state: &self.primaryState) { event in
                    self.onEventReceived?(event)
                } transcriptReadable: { path, sessionId, cwd in
                    self.onTranscriptReadable?(path, sessionId, cwd)
                }
            }
        }
    }

    private func pruneSemanticState(retaining files: Set<URL>, state: inout SemanticState) {
        let retainedPaths = Set(files.map { $0.standardizedFileURL.path })
        let retainedSessionIds = Set(state.transcriptPaths.compactMap { sessionId, path in
            retainedPaths.contains(path) ? sessionId : nil
        })
        state.transcriptPaths = state.transcriptPaths.filter { retainedSessionIds.contains($0.key) }
        state.sessionCwds = state.sessionCwds.filter { retainedSessionIds.contains($0.key) }
        state.turnActiveBySession = state.turnActiveBySession.filter { retainedSessionIds.contains($0.key) }
    }

    // MARK: - Line handling

    private func handleLine(
        _ line: String,
        fileURL: URL,
        state: inout SemanticState,
        emit: (AgentEvent) -> Void,
        transcriptReadable: (String, String, String?) -> Void
    ) {
        let now = dateProvider()

        // Subagent transcripts (`<sessionId>/subagents/agent-*.jsonl`) are not
        // top-level sessions and must not drive the parent's turn lifecycle -
        // the parent idles on its OWN turn end. Ignore them.
        if isSubagentFile(fileURL) { return }

        let sessionId = ClaudeTranscriptMapper.sessionId(from: line)
            ?? ClaudeTranscriptMapper.sessionId(fromFileURL: fileURL)
        guard !sessionId.isEmpty else { return }

        // Remember where this session's transcript lives so the owner can
        // trigger an idempotent token read.
        state.transcriptPaths[sessionId] = fileURL.path
        if let turn = ClaudeTranscriptMapper.assistantTurn(from: line), let cwd = turn.cwd {
            state.sessionCwds[sessionId] = cwd
        }

        // Classify the line into a turn-lifecycle signal. Both edges of a turn
        // come from the transcript: a real user prompt (or the agent starting
        // tool work) opens the turn; an end_turn assistant record (or a
        // turn_duration system record) closes it.
        recompute(
            for: sessionId,
            now: now,
            signal: turnSignal(for: line),
            state: &state,
            emit: emit,
            transcriptReadable: transcriptReadable
        )
    }

    /// The turn-lifecycle meaning of a single transcript line.
    ///
    /// Verified against real transcripts (527 end_turn records, 268 of them
    /// mid-turn): `stop_reason == end_turn` is NOT a reliable turn close - a
    /// single user turn frequently contains several `end_turn` assistant
    /// records (e.g. `... end_turn end_turn` then more work). The deterministic
    /// turn-close signals are:
    ///   - a `turn_duration` system record (100% terminal: always immediately
    ///     followed by the next user prompt),
    ///   - an Escape interrupt marker,
    ///   - a NEW user prompt (definitively ends the previous turn).
    /// `tool_use`/`end_turn` assistant records and tool_result user records all
    /// keep the turn OPEN; only a genuine new prompt reopens a closed turn.
    private enum TurnSignal {
        case open          // a brand-new user prompt: close any prior turn, open a new one
        case keepOpen      // assistant activity within a turn: ensure open, no close
        /// turn_duration or interrupt: turn finished. The reason travels on the
        /// synthesized Stop because the lifecycle adapter suppresses the done
        /// toast only for "interrupted".
        case close(reason: String)
        case none
    }

    private func turnSignal(for line: String) -> TurnSignal {
        // Interrupt and turn_duration are the only hard closes.
        if ClaudeTranscriptMapper.isUserInterrupt(line) { return .close(reason: "interrupted") }
        if ClaudeTranscriptMapper.isTurnDuration(line) { return .close(reason: "transcript_turn_end") }
        // A genuine new user prompt closes the previous turn and opens a new one.
        if ClaudeTranscriptMapper.isUserPrompt(line) { return .open }
        // Any assistant record (tool_use OR end_turn) is mid-turn activity: it
        // keeps the turn open but - crucially - end_turn does NOT close it,
        // because end_turn recurs mid-turn.
        if ClaudeTranscriptMapper.assistantTurn(from: line) != nil { return .keepOpen }
        return .none
    }

    private func recompute(
        for sessionId: String,
        now _: Date,
        signal: TurnSignal,
        state: inout SemanticState,
        emit: (AgentEvent) -> Void,
        transcriptReadable: (String, String, String?) -> Void
    ) {
        let path = state.transcriptPaths[sessionId]
        let cwd = state.sessionCwds[sessionId]

        // Tokens: new bytes may carry completed assistant turns. Idempotent.
        if let path {
            transcriptReadable(path, sessionId, cwd)
        }

        // Turn state machine: emit only on rising edges so we don't spam, and
        // mirror what a real hook would send so the synthesized event flows
        // through the normal fan-out to the Claude Code AgentSystemApp (which owns
        // phase AND the .working mascot behavior). No `source` tag => routes to
        // the Claude connector, exactly like a real hook.
        // Tri-state turn tracking: `true` = open, `false` = known-closed,
        // `nil` = never observed (e.g. opened by a real UserPromptSubmit hook
        // before the monitor began tailing this file). `nil` must still be
        // closeable, so an end signal closes `true` OR `nil`, never `false`.
        // Helpers read the LIVE dict value each call (not a stale local), so a
        // close immediately followed by an open within the same .open signal
        // sees the updated state.
        func emitStartIfNeeded() {
            guard state.turnActiveBySession[sessionId] != true else { return }
            state.turnActiveBySession[sessionId] = true
            emit(AgentEvent(
                hookEventName: HookEventType.userPromptSubmit.rawValue,
                sessionId: sessionId, cwd: cwd, transcriptPath: path
            ))
        }
        // `requireKnownOpen`: only emit a close for a session the monitor saw
        // OPEN (`true`). Used by the new-prompt supersede path - a brand-new
        // session's first prompt must not emit a phantom close.
        // Otherwise (interrupt / turn_duration) close `true` OR `nil` (a session
        // opened by a hook the monitor never saw must still be closeable),
        // never `false` (idempotent).
        func emitClose(reason: String, requireKnownOpen: Bool) {
            let current = state.turnActiveBySession[sessionId]
            let shouldClose = requireKnownOpen ? (current == true) : (current != false)
            guard shouldClose else { return }
            state.turnActiveBySession[sessionId] = false
            emit(AgentEvent(
                hookEventName: HookEventType.stop.rawValue,
                sessionId: sessionId, cwd: cwd, transcriptPath: path, reason: reason
            ))
        }

        switch signal {
        case .open:
            // A new prompt closes any prior KNOWN-open turn, then opens a fresh
            // one. requireKnownOpen avoids a phantom close on a session's very
            // first prompt (tracked == nil).
            emitClose(reason: "transcript_superseded_by_new_prompt", requireKnownOpen: true)
            emitStartIfNeeded()
        case .keepOpen:
            // Mid-turn assistant activity. Open if not already (covers the
            // hook-opened / mid-flight-discovery case); never closes.
            emitStartIfNeeded()
        case .close(let reason):
            // turn_duration or interrupt: a real, terminal close. The parent
            // idles on its own turn end; subagents never gate this.
            emitClose(reason: reason, requireKnownOpen: false)
        case .none:
            break
        }
    }

    // MARK: - Path helpers

    private func isSubagentFile(_ fileURL: URL) -> Bool {
        fileURL.deletingLastPathComponent().lastPathComponent == "subagents"
    }

    private static func registrationOffset(
        _ fileURL: URL,
        startedAt: Date?
    ) -> SessionFileRegistrationOffset {
        guard let startedAt,
              let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path) else {
            return .end
        }
        let created = attributes[.creationDate] as? Date ?? .distantPast
        let modified = attributes[.modificationDate] as? Date ?? .distantPast
        return created >= startedAt && modified >= startedAt ? .beginning : .end
    }

    private static func isMainTranscript(_ url: URL, root: URL) -> Bool {
        let file = url.standardizedFileURL
        let normalizedRoot = root.standardizedFileURL
        // The project folder must be a real folder: a symlinked one could
        // point outside the Claude config dir.
        return file.pathExtension == "jsonl"
            && file.deletingLastPathComponent().deletingLastPathComponent().path == normalizedRoot.path
            && AgentFileAccess.isPlainDirectory(file.deletingLastPathComponent())
    }

    private static func isDirectoryPath(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            || !FileManager.default.fileExists(atPath: url.path)
    }

    private func discoverRelevantTranscripts() -> [URL] {
        Self.discoverMainTranscripts(
            root: rootURL,
            changedSince: dateProvider().addingTimeInterval(-discoveryWindow)
        )
    }

    private static func discoverMainTranscripts(
        root: URL,
        changedSince cutoff: Date
    ) -> [URL] {
        let fm = FileManager.default
        guard let projectDirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return projectDirs.flatMap { projectDir -> [URL] in
            guard isDirectory(projectDir),
                  let entries = try? fm.contentsOfDirectory(
                    at: projectDir,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
            ) else { return [] }
            return entries.filter { fileURL in
                guard isTranscriptFile(fileURL) else { return false }
                return modifiedSince(fileURL, cutoff)
            }
        }.sorted {
            let lhsDate = modificationDate($0)
            let rhsDate = modificationDate($1)
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return $0.path < $1.path
        }.prefix(Self.maximumTrackedTranscriptCount).map { $0 }
    }

    private static func modificationDate(_ url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate ?? .distantPast
    }

    /// A project or session folder below the root. A symlinked folder is
    /// skipped: it could point outside the Claude config dir. The root itself
    /// may be a symlink (dotfile managers create one), since it is opened by
    /// its own path.
    private static func isDirectory(_ url: URL) -> Bool {
        AgentFileAccess.isPlainDirectory(url)
    }

    /// A `.jsonl` regular file that is not a symlink.
    private static func isTranscriptFile(_ url: URL) -> Bool {
        url.pathExtension == "jsonl" && AgentFileAccess.isPlainFile(url)
    }

    private static func modifiedSince(_ url: URL, _ cutoff: Date) -> Bool {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
        return modified >= cutoff
    }
}
