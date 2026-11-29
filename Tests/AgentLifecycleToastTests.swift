import XCTest
@testable import masko

final class AgentLifecycleToastTests: XCTestCase {
    func testCleanStopCreatesTaskCompletedToast() throws {
        let input = AgentLifecycleInput(
            kind: .completed,
            sessionId: "session-1",
            source: "codex",
            projectName: "ProjectA"
        )

        let toast = try XCTUnwrap(AgentLifecycleResolver.resolve(input).notificationToast)

        XCTAssertEqual(toast.title, "ProjectA")
        XCTAssertEqual(toast.body, "Task completed")
        XCTAssertEqual(toast.category, .taskCompleted)
        XCTAssertEqual(toast.sessionId, "session-1")
        XCTAssertEqual(toast.duration, 8)
    }

    func testHermesCleanStopWithoutProjectFallsBackToHermesName() throws {
        let input = AgentLifecycleInput(
            kind: .completed,
            sessionId: "session-1",
            source: "hermes"
        )

        let toast = try XCTUnwrap(AgentLifecycleResolver.resolve(input).notificationToast)

        XCTAssertEqual(toast.title, "Hermes")
        XCTAssertEqual(toast.category, .taskCompleted)
    }

    func testHermesCleanStopWithProjectStillUsesHermesName() throws {
        let input = AgentLifecycleInput(
            kind: .completed,
            sessionId: "session-1",
            source: "hermes",
            projectName: "Project"
        )

        let toast = try XCTUnwrap(AgentLifecycleResolver.resolve(input).notificationToast)

        XCTAssertEqual(toast.title, "Hermes")
        XCTAssertEqual(toast.body, "Task completed")
        XCTAssertEqual(toast.category, .taskCompleted)
    }

    func testHermesCleanStopUsesConversationTitleWhenHermesNamedIt() throws {
        let input = AgentLifecycleInput(
            kind: .completed,
            sessionId: "session-1",
            source: "hermes",
            projectName: "testuser",
            title: "Button colour choice question"
        )

        let toast = try XCTUnwrap(AgentLifecycleResolver.resolve(input).notificationToast)

        XCTAssertEqual(toast.title, "Button colour choice question")
    }

    func testUnknownCleanStopWithoutProjectKeepsGenericProjectFallback() throws {
        let input = AgentLifecycleInput(
            kind: .completed,
            sessionId: "session-1",
            source: "unknown"
        )

        let toast = try XCTUnwrap(AgentLifecycleResolver.resolve(input).notificationToast)

        XCTAssertEqual(toast.title, "Project")
    }

    func testInterruptedStopDoesNotCreateToast() {
        let input = AgentLifecycleInput(
            kind: .interrupted,
            sessionId: "session-1",
            source: "codex"
        )

        XCTAssertNil(AgentLifecycleResolver.resolve(input).notificationToast)
    }

    func testPendingPermissionDoesNotCreateToast() {
        let input = AgentLifecycleInput(
            kind: .completed,
            sessionId: "session-1",
            source: "codex",
            hasActivePermissionRequest: true
        )

        XCTAssertNil(AgentLifecycleResolver.resolve(input).notificationToast)
    }
}

@MainActor
final class CompletedTurnFilterTests: XCTestCase {
    func testOneTurnEndsOnce() {
        let filter = AppRuntimeAgentControl.CompletedTurnFilter()
        let done = AgentLifecycleInput(kind: .completed, sessionId: "s", source: "claude-code")
        let start = Date()
        XCTAssertFalse(filter.isRepeat(done, now: start))
        // The second report of the same end, from the hook or the transcript.
        XCTAssertTrue(filter.isRepeat(done, now: start.addingTimeInterval(2)))
        // Another session, and the next turn, still celebrate.
        XCTAssertFalse(filter.isRepeat(AgentLifecycleInput(kind: .completed, sessionId: "t", source: "claude-code"), now: start))
        XCTAssertFalse(filter.isRepeat(done, now: start.addingTimeInterval(20)))
        // Other kinds are never filtered.
        XCTAssertFalse(filter.isRepeat(AgentLifecycleInput(kind: .failed, sessionId: "s", source: "claude-code"), now: start))
    }
}
