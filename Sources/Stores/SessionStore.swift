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

    var isCompacting: Bool { phase == .compacting }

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
    private(set) var sessions: [AgentSession] = []
    private static let filename = "sessions.json"
    /// Track active subagent IDs per session to prevent double-counting
    private var activeSubagentIds: [String: Set<String>] = [:]

    /// Called when session phase changes and overlay inputs should refresh.
    var onPhasesChanged: (() -> Void)?

    /// Source-scoped Agent App observers. The single legacy callback remains
    /// reserved for the hotkey coordinator.
    private var phaseObservers: [UUID: () -> Void] = [:]

    init() {
        sessions = LocalStorage.load([AgentSession].self, from: Self.filename) ?? []
        normalizeLoadedSessions()
    }

    func reloadFromStorage(userId: String? = nil) {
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
            sessions[i].activeSubagentCount = 0
            activeSubagentIds.removeValue(forKey: sessions[i].id)
            needsPersist = true
        }
        // Name the Claude app conversations restored without a title.
        for i in sessions.indices
        where sessions[i].status == .active && sessions[i].agentSource == .claudeCode && sessions[i].title == nil {
            if sessions[i].hostSessionId == nil {
                sessions[i].hostSessionId = ClaudeDesktopSession.hostSessionId(forCliSessionId: sessions[i].id)
            }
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
        sessions = []
        activeSubagentIds.removeAll()
        notifyPhasesChanged()
    }

    /// Compatibility no-op. Session reconciliation is owned by AgentSessionReconciler.
    func stopTimers() {
    }

    // MARK: - Persistence

    private func persist() {
        LocalStorage.save(sessions, to: Self.filename)
    }

    // MARK: - Computed Properties

    var activeSessions: [AgentSession] {
        sessions.filter { $0.status == .active }
    }

    var runningSessions: [AgentSession] {
        activeSessions.filter { $0.phase == .running }
    }

    var totalActiveSubagents: Int {
        activeSessions.reduce(0) { $0 + $1.activeSubagentCount }
    }

    var totalCompactCount: Int {
        activeSessions.filter { $0.phase == .compacting }.count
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

    private func notifyPhasesChanged() {
        onPhasesChanged?()
        // Snapshot first because an App may unsubscribe during its callback.
        for observer in Array(phaseObservers.values) {
            observer()
        }
    }

    /// Running sessions whose turn ended while Masko could not hear it.
    @discardableResult
    func idleSessions(ids: Set<String>) -> Bool {
        guard !ids.isEmpty else { return false }
        var changed = false
        for i in sessions.indices where ids.contains(sessions[i].id) && sessions[i].phase == .running {
            sessions[i].phase = .idle
            sessions[i].activityDetail = .other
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
        var changed = false
        for i in sessions.indices where ids.contains(sessions[i].id) && sessions[i].status == .active {
            sessions[i].status = .ended
            sessions[i].phase = .idle
            sessions[i].activeSubagentCount = 0
            activeSubagentIds.removeValue(forKey: sessions[i].id)
            changed = true
        }
        if changed {
            persist()
            notifyPhasesChanged()
        }
        return changed
    }

    // MARK: - Event Recording

    /// The agent's own title wins; until it has one, the first message names
    /// the session. The agent's title is read when the session starts, when a
    /// message arrives and when a turn ends, not on every tool event.
    private func refreshTitle(_ session: inout AgentSession, event: AgentSessionEvent) {
        if session.hostSessionId == nil, session.agentSource == .claudeCode {
            session.hostSessionId = ClaudeDesktopSession.hostSessionId(forCliSessionId: session.id)
        }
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

    func recordSessionEvent(_ event: AgentSessionEvent) {
        let sessionId = event.sessionId

        if let index = sessions.firstIndex(where: { $0.id == sessionId }) {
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
                sessions[index].terminalBundleId = Self.resolveBundleId(pid: pid)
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
                } else {
                    // Truly stale event (e.g. idle/end) - count it but skip transitions.
                    persist()
                    return
                }
            }

            sessions[index].activityDetail = event.activityDetail

            // State machine transitions
            switch event.kind {
            case .started:
                sessions[index].status = .active
                sessions[index].phase = .idle
                if let pid = event.terminalPid {
                    sessions[index].terminalPid = pid
                    sessions[index].terminalBundleId = Self.resolveBundleId(pid: pid)
                }
                if let pid = event.shellPid {
                    sessions[index].shellPid = pid
                }

            case .running:
                sessions[index].phase = .running

            case .compacting:
                sessions[index].phase = .compacting

            case .idle:
                sessions[index].phase = .idle

            case .ended:
                sessions[index].status = .ended
                sessions[index].phase = .idle
                sessions[index].activeSubagentCount = 0
                activeSubagentIds.removeValue(forKey: sessionId)

            case let .subagentStarted(agentId):
                sessions[index].phase = .running
                if let agentId {
                    var ids = activeSubagentIds[sessionId] ?? []
                    ids.insert(agentId)
                    activeSubagentIds[sessionId] = ids
                    sessions[index].activeSubagentCount = ids.count
                } else {
                    sessions[index].activeSubagentCount += 1
                }

            case let .subagentStopped(agentId):
                if let agentId {
                    activeSubagentIds[sessionId]?.remove(agentId)
                    sessions[index].activeSubagentCount = activeSubagentIds[sessionId]?.count ?? 0
                } else {
                    sessions[index].activeSubagentCount = max(0, sessions[index].activeSubagentCount - 1)
                }
                sessions[index].phase = sessions[index].activeSubagentCount > 0 ? .running : .idle
            }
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
                session.terminalBundleId = Self.resolveBundleId(pid: pid)
            }
            session.shellPid = event.shellPid
            session.transcriptPath = event.transcriptPath
            session.hostSessionId = event.hostSessionId
            refreshTitle(&session, event: event)
            session.activityDetail = event.activityDetail
            sessions.insert(session, at: 0)
        }
        persist()
        // Notify on EVERY phase-mutating path (started/running/compacting/idle/
        // ended/reactivation/new-session), not just .ended, so phase-derived
        // consumers (stats pill and Agent Apps) refresh on time.
        notifyPhasesChanged()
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

    private static func resolveBundleId(pid: Int) -> String? {
        NSRunningApplication(processIdentifier: pid_t(pid))?.bundleIdentifier
    }
}
