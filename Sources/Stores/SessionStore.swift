import AppKit
import Foundation

struct AgentSession: Identifiable, Codable {
    let id: String // session_id from hook event
    let projectDir: String?
    let projectName: String?
    var agentSource: AgentSource = .claudeCode
    var status: Status
    var phase: Phase = .idle
    var eventCount: Int
    var startedAt: Date
    var lastEventAt: Date?
    var lastToolName: String?
    var activeSubagentCount: Int = 0
    var terminalPid: Int?
    var terminalBundleId: String?
    var shellPid: Int?
    var transcriptPath: String?
    /// The Claude desktop app's id for this conversation (`local_…`): clicking
    /// the session opens it. Nil for agents outside the Claude app.
    var hostSessionId: String?
    /// The conversation's title, as the agent shows it. Nil when unknown.
    var title: String?
    /// What the running turn does right now, for the mascot. Memory only: it
    /// is not in `CodingKeys`.
    var activityDetail: AgentSessionActivity.Detail = .other

    init(
        id: String,
        projectDir: String?,
        projectName: String?,
        agentSource: AgentSource = .claudeCode,
        status: Status,
        phase: Phase = .idle,
        eventCount: Int,
        startedAt: Date,
        lastEventAt: Date?,
        lastToolName: String? = nil,
        activeSubagentCount: Int = 0,
        terminalPid: Int? = nil,
        shellPid: Int? = nil,
        transcriptPath: String? = nil
    ) {
        self.id = id
        self.projectDir = projectDir
        self.projectName = projectName
        self.agentSource = agentSource
        self.status = status
        self.phase = phase
        self.eventCount = eventCount
        self.startedAt = startedAt
        self.lastEventAt = lastEventAt
        self.lastToolName = lastToolName
        self.activeSubagentCount = activeSubagentCount
        self.terminalPid = terminalPid
        self.shellPid = shellPid
        self.transcriptPath = transcriptPath
    }

    enum Status: String, Codable {
        case active, ended

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = raw == "active" ? .active : .ended
        }
    }

    enum Phase: String, Codable {
        case idle       // After Stop or SessionStart, waiting for user input
        case running    // After UserPromptSubmit or tool use, agent is working
        case compacting // After PreCompact, context compaction in progress
    }

    enum CodingKeys: String, CodingKey {
        case id
        case projectDir
        case projectName
        case agentSource
        case status
        case phase
        case eventCount
        case startedAt
        case lastEventAt
        case lastToolName
        case activeSubagentCount
        case terminalPid
        case shellPid
        case transcriptPath
        case hostSessionId
        case title
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        projectDir = try container.decodeIfPresent(String.self, forKey: .projectDir)
        projectName = try container.decodeIfPresent(String.self, forKey: .projectName)
        if let source = try container.decodeIfPresent(AgentSource.self, forKey: .agentSource) {
            agentSource = source
        } else {
            enum LegacyCodingKeys: String, CodingKey { case assistantSource }
            let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
            if let legacySource = try legacyContainer.decodeIfPresent(String.self, forKey: .assistantSource) {
                agentSource = AgentSource(rawSource: legacySource)
            } else {
                agentSource = .unknown
            }
        }
        status = try container.decode(Status.self, forKey: .status)
        phase = try container.decodeIfPresent(Phase.self, forKey: .phase) ?? .idle
        eventCount = try container.decode(Int.self, forKey: .eventCount)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        lastEventAt = try container.decodeIfPresent(Date.self, forKey: .lastEventAt)
        lastToolName = try container.decodeIfPresent(String.self, forKey: .lastToolName)
        activeSubagentCount = try container.decodeIfPresent(Int.self, forKey: .activeSubagentCount) ?? 0
        terminalPid = try container.decodeIfPresent(Int.self, forKey: .terminalPid)
        shellPid = try container.decodeIfPresent(Int.self, forKey: .shellPid)
        transcriptPath = try container.decodeIfPresent(String.self, forKey: .transcriptPath)
        hostSessionId = try container.decodeIfPresent(String.self, forKey: .hostSessionId)
        title = try container.decodeIfPresent(String.self, forKey: .title)
    }
}

@Observable
final class SessionStore {
    private(set) var sessions: [AgentSession] = [] {
        didSet { activeSessionsCache = nil }
    }
    /// `activeSessions` until `sessions` changes. Several observers read it
    /// on every agent event, and each read filtered every saved session.
    @ObservationIgnored private var activeSessionsCache: [AgentSession]?
    /// The app of each terminal process seen, by pid with the process's
    /// start time, so a reused pid is asked again.
    @ObservationIgnored private var terminalBundleIds: [Int: (startTime: timeval, bundleId: String)] = [:]
    private static let filename = "sessions.json"
    /// Per session: whether a turn is open (a prompt or tool ran and no
    /// Stop came yet) and its live subagents, named ones by id so a repeated
    /// start is not counted twice, anonymous ones by count (invariant I06).
    private struct TurnState {
        var isOpen = false
        var named: Set<String> = []
        var anonymous = 0
        var subagentCount: Int { named.count + anonymous }
    }
    private var turnStates: [String: TurnState] = [:]

    /// Called when session phase changes and overlay inputs should refresh.
    var onPhasesChanged: (() -> Void)?

    /// Source-scoped Agent App observers. The single legacy callback remains
    /// reserved for the hotkey coordinator.
    private var phaseObservers: [UUID: () -> Void] = [:]

    /// Told the ids of sessions `endSessions` ended (the reconciler, with no
    /// SessionEnd hook), so their cards close too (invariant I08).
    private var endedSessionObservers: [UUID: (Set<String>) -> Void] = [:]

    init() {
        sessions = LocalStorage.load([AgentSession].self, from: Self.filename) ?? []
        normalizeLoadedSessions()
    }

    func reloadFromStorage(userId: String? = nil) {
        pendingCounterSave?.cancel()
        pendingCounterSave = nil
        sessions = LocalStorage.load([AgentSession].self, from: Self.filename, userId: userId) ?? []
        normalizeLoadedSessions()
        // Reload replaces the whole authoritative set, even when no stale
        // running phase needed normalization. Apps must clear requests owned
        // by sessions from the previous account.
        notifyPhasesChanged()
    }

    private func normalizeLoadedSessions() {
        var needsPersist = false
        let beforeCount = sessions.count
        sessions.removeAll { $0.id.hasPrefix("doctor-test-") }
        if sessions.count != beforeCount {
            needsPersist = true
        }

        // On launch, no session can be mid-compact - reset any stale compacting phase
        for i in sessions.indices where sessions[i].phase == .compacting {
            sessions[i].phase = .idle
            needsPersist = true
        }

        // A `.running` phase cannot survive a restart as truth: the agent that
        // was working is no longer driving this process. Reset stale running
        // sessions to `.idle` so a crash mid-turn does not leave the mascot
        // pinned "working" forever. A genuinely still-active session is
        // re-promoted within one poll by the transcript monitor (or the next
        // hook), so this is safe and self-correcting.
        for i in sessions.indices where sessions[i].phase == .running {
            sessions[i].phase = .idle
            needsPersist = true
        }
        // No subagent survives a restart either, whatever the phase: an idle
        // session can still carry a count when its Stop came before the
        // subagents' stops.
        for i in sessions.indices where sessions[i].activeSubagentCount != 0 {
            sessions[i].activeSubagentCount = 0
            needsPersist = true
        }
        turnStates.removeAll()
        // Name the Claude app conversations restored without a title.
        for i in sessions.indices
        where sessions[i].status == .active && sessions[i].agentSource == .claudeCode && sessions[i].title == nil {
            lookUpHostSessionId(&sessions[i])
            if let host = sessions[i].hostSessionId, let title = ClaudeDesktopSession.title(hostSessionId: host) {
                sessions[i].title = title
                needsPersist = true
            }
        }
        if needsPersist {
            persist()
        }
    }

    func clearInMemorySessions() {
        guard !sessions.isEmpty else { return }
        pendingCounterSave?.cancel()
        pendingCounterSave = nil
        sessions = []
        turnStates.removeAll()
        notifyPhasesChanged()
    }

    /// Compatibility no-op. Session reconciliation is owned by AgentSessionReconciler.
    func stopTimers() {
    }

    // MARK: - Persistence

    /// Writes `sessions.json` now. For every change a relaunch must see:
    /// a new session, a status, a phase, a title, a terminal.
    private func persist() {
        pendingCounterSave?.cancel()
        pendingCounterSave = nil
        LocalStorage.save(sessions, to: Self.filename)
    }

    /// Writes `sessions.json` within a few seconds, for an event that only
    /// moved a session's counters (event count, last event time, last tool).
    ///
    /// Performance: a working agent sends several tool events per second
    /// and each one used to encode and rewrite the whole file (about 100 KB,
    /// 58% of the hook handler's main-thread time). Now at most one write
    /// per `counterSaveDelay` for those.
    private func persistSoon() {
        guard pendingCounterSave == nil else { return }
        let userId = LocalStorage.currentUserId
        let save = DispatchWorkItem { [weak self] in
            guard let self, self.pendingCounterSave != nil else { return }
            self.pendingCounterSave = nil
            // The account changed meanwhile: these sessions are not its own.
            guard LocalStorage.currentUserId == userId else { return }
            LocalStorage.save(self.sessions, to: Self.filename)
        }
        pendingCounterSave = save
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.counterSaveDelay, execute: save)
    }

    /// Writes the counters still waiting. Called when Masko quits.
    func savePendingChanges() {
        guard pendingCounterSave != nil else { return }
        persist()
    }

    private static let counterSaveDelay: TimeInterval = 5
    @ObservationIgnored private var pendingCounterSave: DispatchWorkItem?

    /// True when `before` and `after` would differ in `sessions.json` only
    /// by their counters.
    private static func differOnlyByCounters(_ before: AgentSession, _ after: AgentSession) -> Bool {
        before.agentSource == after.agentSource
            && before.startedAt == after.startedAt
            && before.status == after.status
            && before.phase == after.phase
            && before.activeSubagentCount == after.activeSubagentCount
            && before.terminalPid == after.terminalPid
            && before.shellPid == after.shellPid
            && before.transcriptPath == after.transcriptPath
            && before.hostSessionId == after.hostSessionId
            && before.title == after.title
    }

    // MARK: - Computed Properties

    var activeSessions: [AgentSession] {
        // Read `sessions` first, so an observer of this value still observes it.
        let all = sessions
        if let activeSessionsCache { return activeSessionsCache }
        let active = all.filter { $0.status == .active }
        activeSessionsCache = active
        return active
    }

    func activity(for source: AgentSource) -> [AgentSessionActivity] {
        activeSessions
            .filter { $0.agentSource == source }
            .map { session in
                let phase: AgentSessionActivity.Phase
                switch session.phase {
                case .idle: phase = .idle
                case .running: phase = .running
                case .compacting: phase = .compacting
                }
                return AgentSessionActivity(
                    sessionId: session.id,
                    phase: phase,
                    detail: phase == .running ? session.activityDetail : .other,
                    title: session.title
                )
            }
            .sorted { $0.sessionId < $1.sessionId }
    }

    @discardableResult
    func observePhases(_ observer: @escaping () -> Void) -> UUID {
        let id = UUID()
        phaseObservers[id] = observer
        return id
    }

    func removePhaseObserver(_ id: UUID) {
        phaseObservers.removeValue(forKey: id)
    }

    @discardableResult
    func observeEndedSessions(_ observer: @escaping (Set<String>) -> Void) -> UUID {
        let id = UUID()
        endedSessionObservers[id] = observer
        return id
    }

    func removeEndedSessionObserver(_ id: UUID) {
        endedSessionObservers.removeValue(forKey: id)
    }

    private func notifyPhasesChanged() {
        onPhasesChanged?()
        // Snapshot first because an App may unsubscribe during its callback.
        for observer in Array(phaseObservers.values) {
            observer()
        }
    }

    /// Lists the sessions Masko for Mac had open when it handed this Mac
    /// over. Without them an open session is unknown here until it does
    /// something new, so a person with five terminals open saw none, then
    /// one. They come in idle, as after a restart; the reconciler ends the
    /// ones whose agent is gone or long silent, by the rules of any other
    /// session. Returns how many were added.
    @discardableResult
    func adoptOpenSessions(_ open: [AgentSession]) -> Int {
        var known = Set(sessions.map(\.id))
        var added = 0
        for var session in open where session.status == .active && known.insert(session.id).inserted {
            session.phase = .idle
            session.activeSubagentCount = 0
            sessions.insert(session, at: 0)
            added += 1
        }
        guard added > 0 else { return 0 }
        persist()
        notifyPhasesChanged()
        return added
    }

    /// Running sessions whose turn ended while Masko could not hear it.
    @discardableResult
    func idleSessions(ids: Set<String>) -> Bool {
        guard !ids.isEmpty else { return false }
        var changed = false
        for i in sessions.indices where ids.contains(sessions[i].id) && sessions[i].phase == .running {
            sessions[i].phase = .idle
            sessions[i].activityDetail = .other
            turnStates[sessions[i].id]?.isOpen = false
            changed = true
        }
        if changed {
            persist()
            notifyPhasesChanged()
        }
        return changed
    }

    @discardableResult
    func endSessions(ids: Set<String>) -> Bool {
        guard !ids.isEmpty else { return false }
        var ended: Set<String> = []
        for i in sessions.indices where ids.contains(sessions[i].id) && sessions[i].status == .active {
            sessions[i].status = .ended
            sessions[i].phase = .idle
            sessions[i].activeSubagentCount = 0
            turnStates.removeValue(forKey: sessions[i].id)
            ended.insert(sessions[i].id)
        }
        guard !ended.isEmpty else { return false }
        persist()
        notifyPhasesChanged()
        for observer in Array(endedSessionObservers.values) {
            observer(ended)
        }
        return true
    }

    // MARK: - Event Recording

    /// The agent's own title wins; until it has one, the first message names
    /// the session. The agent's title is read when the session starts, when a
    /// message arrives and when a turn ends, not on every tool event.
    private func refreshTitle(_ session: inout AgentSession, event: AgentSessionEvent) {
        lookUpHostSessionId(&session)
        if let sent = event.agentTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !sent.isEmpty {
            session.title = sent
            return
        }
        if session.title == nil, let fromPrompt = AgentSessionTitles.title(fromPrompt: event.prompt) {
            session.title = fromPrompt
        }
        let readsAgentTitle = event.prompt != nil || event.kind == .idle || event.kind == .started
            || session.eventCount <= 1
            || (session.title == nil && session.hostSessionId != nil)
        guard readsAgentTitle,
              let agentTitle = AgentSessionTitles.agentTitle(
                  source: session.agentSource,
                  sessionId: session.id,
                  hostSessionId: session.hostSessionId
              ) else { return }
        session.title = agentTitle
    }

    /// Fills a Claude Code session's Claude app id when an earlier scan of
    /// the app's files knows it. Otherwise the scan runs in the background
    /// and `fillHostSessionId` names the session when it finishes.
    private func lookUpHostSessionId(_ session: inout AgentSession) {
        guard session.hostSessionId == nil, session.agentSource == .claudeCode else { return }
        let sessionId = session.id
        session.hostSessionId = ClaudeDesktopSession.hostSessionIdWithoutWaiting(
            forCliSessionId: sessionId
        ) { [weak self] host in
            self?.fillHostSessionId(host, sessionId: sessionId)
        }
    }

    private func fillHostSessionId(_ host: String, sessionId: String) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionId }),
              sessions[index].hostSessionId == nil else { return }
        sessions[index].hostSessionId = host
        if let title = AgentSessionTitles.agentTitle(
            source: sessions[index].agentSource,
            sessionId: sessionId,
            hostSessionId: host
        ) {
            sessions[index].title = title
        }
        persist()
    }

    func recordSessionEvent(_ event: AgentSessionEvent) {
        let sessionId = event.sessionId

        if let index = sessions.firstIndex(where: { $0.id == sessionId }) {
            let before = sessions[index]
            sessions[index].eventCount += 1
            sessions[index].lastEventAt = event.occurredAt
            if let toolName = event.toolName {
                sessions[index].lastToolName = toolName
            }
            if event.source != .unknown {
                sessions[index].agentSource = event.source
            }
            if let path = event.transcriptPath, sessions[index].transcriptPath == nil {
                sessions[index].transcriptPath = path
            }
            if let pid = event.terminalPid {
                sessions[index].terminalPid = pid
                sessions[index].terminalBundleId = terminalBundleId(pid: pid)
            }
            if let pid = event.shellPid {
                sessions[index].shellPid = pid
            }
            if let host = event.hostSessionId {
                sessions[index].hostSessionId = host
            }
            refreshTitle(&sessions[index], event: event)

            // Reactivate ended sessions when active-work events arrive
            // (handles app restart while Claude Code is mid-session)
            if sessions[index].status == .ended {
                if Self.reactivatesEndedSession(event.kind) {
                    sessions[index].status = .active
                    sessions[index].phase = Self.phase(forReactivated: event.kind)
                    sessions[index].activeSubagentCount = 0
                    turnStates.removeValue(forKey: sessionId)
                } else {
                    // Truly stale event (e.g. idle/end) - count it but skip transitions.
                    persistAfterEvent(before: before, after: sessions[index])
                    return
                }
            }

            sessions[index].activityDetail = event.activityDetail

            // State machine transitions
            if case .started = event.kind {
                sessions[index].status = .active
                if let pid = event.terminalPid {
                    sessions[index].terminalPid = pid
                    sessions[index].terminalBundleId = terminalBundleId(pid: pid)
                }
                if let pid = event.shellPid {
                    sessions[index].shellPid = pid
                }
            }
            applyTurn(event.kind, to: &sessions[index])
            assert(
                sessions[index].activeSubagentCount >= 0
                    && (sessions[index].status == .active
                        || (sessions[index].phase == .idle && sessions[index].activeSubagentCount == 0)),
                "an ended session is idle with no subagent (invariant I06)"
            )
            persistAfterEvent(before: before, after: sessions[index])
        } else {
            guard Self.createsSession(event.kind) else { return }

            // New session
            var session = AgentSession(
                id: sessionId,
                projectDir: event.projectDir,
                projectName: event.projectName,
                agentSource: event.source,
                status: .active,
                phase: Self.phase(forNewSession: event.kind),
                eventCount: 1,
                startedAt: event.occurredAt,
                lastEventAt: event.occurredAt
            )
            session.terminalPid = event.terminalPid
            if let pid = event.terminalPid {
                session.terminalBundleId = terminalBundleId(pid: pid)
            }
            session.shellPid = event.shellPid
            session.transcriptPath = event.transcriptPath
            session.hostSessionId = event.hostSessionId
            refreshTitle(&session, event: event)
            session.activityDetail = event.activityDetail
            applyTurn(event.kind, to: &session)
            sessions.insert(session, at: 0)
            persist()
        }
        // Notify on EVERY phase-mutating path (started/running/compacting/idle/
        // ended/reactivation/new-session), not just .ended, so phase-derived
        // consumers (stats pill and Agent Apps) refresh on time.
        notifyPhasesChanged()
    }

    /// The phase and subagent count after `kind`. A turn stays running or
    /// compacting until its Stop, whatever its subagents do. Subagents can
    /// outlive the Stop (background agents) and only a session end clears
    /// them; a subagent's stop never wakes an idle session (invariant I06).
    private func applyTurn(_ kind: AgentSessionEvent.Kind, to session: inout AgentSession) {
        var turn = turnStates[session.id] ?? TurnState()
        switch kind {
        case .started:
            turn.isOpen = false
            session.phase = .idle
        case .running:
            turn.isOpen = true
            session.phase = .running
        case .compacting:
            turn.isOpen = true
            session.phase = .compacting
        case .idle:
            turn.isOpen = false
            session.phase = .idle
        case .ended:
            turn = TurnState()
            session.status = .ended
            session.phase = .idle
        case let .subagentStarted(agentId):
            if let agentId { turn.named.insert(agentId) } else { turn.anonymous += 1 }
            session.phase = .running
        case let .subagentStopped(agentId):
            if let agentId { turn.named.remove(agentId) } else { turn.anonymous = max(0, turn.anonymous - 1) }
            if !turn.isOpen, turn.subagentCount == 0 {
                session.phase = .idle
            } else if session.phase == .compacting {
                // A subagent event means compaction is over (CLAUDE-08).
                session.phase = .running
            }
        }
        session.activeSubagentCount = turn.subagentCount
        if turn.isOpen || turn.subagentCount > 0 {
            turnStates[session.id] = turn
        } else {
            turnStates.removeValue(forKey: session.id)
        }
    }

    private func persistAfterEvent(before: AgentSession, after: AgentSession) {
        if Self.differOnlyByCounters(before, after) {
            persistSoon()
        } else {
            persist()
        }
    }

    private static func createsSession(_ kind: AgentSessionEvent.Kind) -> Bool {
        switch kind {
        case .started, .running, .compacting, .subagentStarted:
            return true
        case .idle, .ended, .subagentStopped:
            return false
        }
    }

    private static func reactivatesEndedSession(_ kind: AgentSessionEvent.Kind) -> Bool {
        switch kind {
        case .started, .running, .compacting, .subagentStarted:
            return true
        case .idle, .ended, .subagentStopped:
            return false
        }
    }

    private static func phase(forNewSession kind: AgentSessionEvent.Kind) -> AgentSession.Phase {
        switch kind {
        case .compacting:
            return .compacting
        case .running, .subagentStarted:
            return .running
        case .started, .idle, .ended, .subagentStopped:
            return .idle
        }
    }

    private static func phase(forReactivated kind: AgentSessionEvent.Kind) -> AgentSession.Phase {
        phase(forNewSession: kind)
    }

    /// Performance: asking LaunchServices is a synchronous XPC call, and
    /// it ran on the main thread for every agent event. A running process
    /// keeps its app, so the answer is kept while the process lives.
    private func terminalBundleId(pid: Int) -> String? {
        let startTime = Self.startTime(ofProcess: pid)
        if let startTime, let kept = terminalBundleIds[pid],
           kept.startTime.tv_sec == startTime.tv_sec, kept.startTime.tv_usec == startTime.tv_usec {
            return kept.bundleId
        }
        let bundleId = NSRunningApplication(processIdentifier: pid_t(pid))?.bundleIdentifier
        if let startTime, let bundleId {
            terminalBundleIds[pid] = (startTime, bundleId)
        } else {
            terminalBundleIds[pid] = nil
        }
        return bundleId
    }

    private static func startTime(ofProcess pid: Int) -> timeval? {
        guard pid > 0, pid <= Int(Int32.max) else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        guard sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == Int32(pid) else { return nil }
        return info.kp_proc.p_starttime
    }
}
