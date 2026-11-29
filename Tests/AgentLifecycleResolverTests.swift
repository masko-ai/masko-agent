import XCTest
@testable import masko

final class AgentLifecycleResolverTests: XCTestCase {
    func testAgentLifecycleCleanStopProducesNotificationAndCelebrateInput() throws {
        let decision = AgentLifecycleResolver.resolve(
            AgentLifecycleInput(
                kind: .completed,
                sessionId: "session-1",
                source: "codex",
                projectName: "ProjectA"
            )
        )

        let toast = try XCTUnwrap(decision.notificationToast)
        XCTAssertEqual(toast.title, "ProjectA")
        XCTAssertEqual(toast.body, "Task completed")
        let request = try XCTUnwrap(decision.mascotRequestedInputs.first)
        XCTAssertEqual(request.id, "agent-lifecycle:session-1:celebrate")
        XCTAssertEqual(request.family, .celebrate)
        XCTAssertEqual(request.mode, .interrupt)
        XCTAssertEqual(request.routingPolicy, MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop))
        XCTAssertEqual(request.loopExitMode, .immediate)
        XCTAssertEqual(request.priority, 90)
        XCTAssertEqual(request.inputLifetime, .pulse)
        XCTAssertEqual(request.dedupeKey, "agent-lifecycle:session-1:celebrate")
        let expiresAt = try XCTUnwrap(request.expiresAt)
        XCTAssertEqual(expiresAt.timeIntervalSinceNow, 4, accuracy: 1.0)
    }

    func testAgentLifecycleStopFailureProducesErrorMascotInputOnly() throws {
        let decision = AgentLifecycleResolver.resolve(
            AgentLifecycleInput(
                kind: .failed,
                sessionId: "session-1",
                source: "claude-code"
            )
        )

        XCTAssertNil(decision.notificationToast)
        let request = try XCTUnwrap(decision.mascotRequestedInputs.first)
        XCTAssertEqual(request.id, "agent-lifecycle:session-1:error")
        XCTAssertEqual(request.source, "claude-code")
        XCTAssertEqual(request.family, .error)
        XCTAssertEqual(request.mode, .interrupt)
        XCTAssertEqual(request.routingPolicy, MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop))
        XCTAssertEqual(request.loopExitMode, .immediate)
        XCTAssertEqual(request.priority, 94)
        XCTAssertEqual(request.dedupeKey, "agent-lifecycle:session-1:error")
        XCTAssertNotNil(request.expiresAt)
    }

    func testAgentLifecyclePendingPermissionSuppressesNotificationAndMascotInputs() {
        let decision = AgentLifecycleResolver.resolve(
            AgentLifecycleInput(
                kind: .completed,
                sessionId: "session-1",
                source: "codex",
                hasActivePermissionRequest: true
            )
        )

        XCTAssertNil(decision.notificationToast)
        XCTAssertTrue(decision.mascotRequestedInputs.isEmpty)
    }

    func testAgentLifecycleInterruptedStopProducesNoDecisionPayload() {
        let decision = AgentLifecycleResolver.resolve(
            AgentLifecycleInput(
                kind: .interrupted,
                sessionId: "session-1",
                source: "codex"
            )
        )

        XCTAssertNil(decision.notificationToast)
        XCTAssertTrue(decision.mascotRequestedInputs.isEmpty)
    }
}
