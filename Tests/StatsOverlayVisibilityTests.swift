import XCTest
@testable import masko

final class StatsOverlayVisibilityTests: XCTestCase {
    func testHiddenWhenAllMetricsAreZero() {
        XCTAssertTrue(
            AgentStatsDisplayState.Stats(
                activeSessionCount: 0,
                activeSubagentCount: 0,
                compactCount: 0,
                activeInteractionCount: 0,
                runningSessionCount: 0
            ).isEmpty
        )
    }

    func testVisibleWhenAnyMetricIsNonZero() {
        XCTAssertFalse(
            AgentStatsDisplayState.Stats(
                activeSessionCount: 1,
                activeSubagentCount: 0,
                compactCount: 0,
                activeInteractionCount: 0,
                runningSessionCount: 0
            ).isEmpty
        )
        XCTAssertFalse(
            AgentStatsDisplayState.Stats(
                activeSessionCount: 0,
                activeSubagentCount: 1,
                compactCount: 0,
                activeInteractionCount: 0,
                runningSessionCount: 0
            ).isEmpty
        )
        XCTAssertFalse(
            AgentStatsDisplayState.Stats(
                activeSessionCount: 0,
                activeSubagentCount: 0,
                compactCount: 1,
                activeInteractionCount: 0,
                runningSessionCount: 0
            ).isEmpty
        )
        XCTAssertFalse(
            AgentStatsDisplayState.Stats(
                activeSessionCount: 0,
                activeSubagentCount: 0,
                compactCount: 0,
                activeInteractionCount: 1,
                runningSessionCount: 0
            ).isEmpty
        )
        XCTAssertFalse(
            AgentStatsDisplayState.Stats(
                activeSessionCount: 0,
                activeSubagentCount: 0,
                compactCount: 0,
                activeInteractionCount: 0,
                runningSessionCount: 1
            ).isEmpty
        )
    }
}
