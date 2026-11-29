import Foundation

@MainActor
final class ControlSessionSurface {
    private let sessionReader: any ControlSessionReading

    init(sessionReader: any ControlSessionReading) {
        self.sessionReader = sessionReader
    }

    var activeSessions: [AgentSession] {
        sessionReader.activeSessions
    }

    var activeSessionSwitcherItems: [SessionSwitcherStore.Item] {
        activeSessions.map { session in
            let badge = session.agentSource == .claudeCode
                ? ClaudeAccountRegistry.badge(forTranscriptPath: session.transcriptPath)
                : nil
            return SessionSwitcherStore.Item(
                id: session.id,
                projectLabel: Self.projectLabel(for: session),
                phase: session.phase,
                startedAt: session.startedAt,
                lastEventAt: session.lastEventAt,
                accountLabel: badge?.label,
                accountColorName: badge?.colorName
            )
        }
    }

    var isAnySessionWorking: Bool {
        activeSessions.contains { $0.phase == .running || $0.phase == .compacting }
    }

    var activeSessionCount: Int {
        activeSessions.count
    }

    func projectName(forSessionId sessionId: String?) -> String? {
        guard let sessionId,
              let session = sessionReader.sessions.first(where: { $0.id == sessionId }) else {
            return nil
        }
        return session.projectName
    }

    /// What the stats pill shows for the given agent apps (nil means all).
    /// A pill with nothing to count is `.empty`, so an idle channel never
    /// republishes for a source set nobody sees.
    func agentStatsDisplayState(
        allowedSourceAppIds: Set<String>?,
        activeInteractionCount: Int,
        activeRequestSourceIds: Set<String>
    ) -> AgentStatsDisplayState {
        let activeSessions = activeSessions.filter { session in
            guard let allowedSourceAppIds else { return true }
            return allowedSourceAppIds.contains(session.agentSource.appId)
        }
        let displaySessions = activeSessions.filter {
            $0.phase != .idle || $0.activeSubagentCount > 0
        }
        let stats = AgentStatsDisplayState.Stats(
            activeSessionCount: displaySessions.count,
            activeSubagentCount: activeSessions.reduce(0) { $0 + $1.activeSubagentCount },
            compactCount: activeSessions.filter { $0.phase == .compacting }.count,
            activeInteractionCount: activeInteractionCount,
            runningSessionCount: activeSessions.filter { $0.phase == .running }.count,
            activeAccountColorNames: Self.activeAccountColorNames(for: displaySessions)
        )
        guard !stats.isEmpty else { return .empty }
        return AgentStatsDisplayState(
            stats: stats,
            sourceAppIds: Set(displaySessions.map { $0.agentSource.appId }).union(activeRequestSourceIds),
            isVisible: true
        )
    }

    /// Colors of the Claude accounts driving the displayed sessions - the
    /// stats pill renders one dot per account so two accounts working at
    /// once read as two dots. Empty with a single account (no visual change).
    private static func activeAccountColorNames(for sessions: [AgentSession]) -> [String] {
        guard ClaudeAccountRegistry.hasMultipleAccounts else { return [] }
        let claudeSessions = sessions.filter { $0.agentSource == .claudeCode }
        guard !claudeSessions.isEmpty else { return [] }
        return ClaudeAccountRegistry.allAccounts
            .filter { account in
                claudeSessions.contains {
                    ClaudeAccountRegistry.account(forTranscriptPath: $0.transcriptPath)?.id == account.id
                }
            }
            .map(\.colorName)
    }

    private static func projectLabel(for session: AgentSession) -> String {
        if let title = session.title { return title }
        if let projectName = session.projectName { return projectName }
        if let projectDir = session.projectDir {
            return URL(fileURLWithPath: projectDir).lastPathComponent
        }
        return "Session"
    }
}
