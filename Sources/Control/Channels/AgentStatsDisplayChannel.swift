import Foundation

/// The compact agent stats pill (Claude Code, Codex and similar agents): the
/// composition publishes counts here and the views render what it holds.
@Observable
@MainActor
final class AgentStatsDisplayChannel {
    private(set) var displayState: AgentStatsDisplayState = .empty
    private(set) var revision = 0

    func publish(_ state: AgentStatsDisplayState) {
        guard displayState != state else { return }
        displayState = state
        revision += 1
    }

    func clear() {
        publish(.empty)
    }
}

struct AgentStatsDisplayState: Equatable {
    struct Stats: Equatable {
        let activeSessionCount: Int
        let activeSubagentCount: Int
        let compactCount: Int
        let activeInteractionCount: Int
        let runningSessionCount: Int
        /// Colors of Claude accounts with displayed sessions, in registry
        /// order. Empty unless 2+ accounts are configured.
        var activeAccountColorNames: [String] = []

        /// Nothing to count, so the pill stays hidden.
        var isEmpty: Bool {
            activeSessionCount == 0 &&
                activeSubagentCount == 0 &&
                compactCount == 0 &&
                activeInteractionCount == 0 &&
                runningSessionCount == 0
        }
    }

    static let empty = AgentStatsDisplayState(
        stats: Stats(
            activeSessionCount: 0,
            activeSubagentCount: 0,
            compactCount: 0,
            activeInteractionCount: 0,
            runningSessionCount: 0
        ),
        sourceAppIds: [],
        isVisible: false
    )

    let stats: Stats
    let sourceAppIds: Set<String>
    let isVisible: Bool
}
