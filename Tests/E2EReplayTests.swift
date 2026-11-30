import XCTest
@testable import masko

/// Protocol-replay tests: load captured Claude Code hook payloads,
/// play them through the same pipeline used in production, and assert
/// on the downstream behaviour. Any future change to how we decode,
/// classify, or dispatch responses — on either side — trips one of
/// these tests before users notice.
///
/// Fixtures live in `Tests/Fixtures/claude-code/v<VERSION>/` where
/// `<VERSION>` matches the Claude Code `claude --version` stamp. When a
/// new Claude Code version ships a new payload shape, add a new
/// directory and a new `testReplay_v<VERSION>_...` test per fixture.
///
/// Baseline: **v2.1.114** (April 2026).
@MainActor
final class E2EReplayTests: XCTestCase {

    private var harness: E2EHarness!

    override func setUp() async throws {
        harness = E2EHarness()
    }

    override func tearDown() async throws {
        harness.shutdown()
        harness = nil
    }

    // MARK: - v2.1.114: PermissionRequest for Bash

    func testReplay_v2_1_114_PermissionBashAllowFlow() async throws {
        let transport = MockResponseTransport()
        guard let (task, id) = try await harness.replayActive(
            fixture: "claude-code/v2.1.114/permission-bash.json",
            transport: transport
        ) else {
            XCTFail("Fixture did not produce a pending notification")
            return
        }

        harness.notifications.controlResponseResolver.resolve(id: id, kind: .decision(.allow, isExpired: false))
        await task.value

        XCTAssertEqual(transport.decisionCalls, [.allow])
    }

    func testReplay_v2_1_114_PermissionBashDenyFlow() async throws {
        let transport = MockResponseTransport()
        guard let (task, id) = try await harness.replayActive(
            fixture: "claude-code/v2.1.114/permission-bash.json",
            transport: transport
        ) else {
            XCTFail("Fixture did not produce a pending notification")
            return
        }

        harness.notifications.controlResponseResolver.resolve(id: id, kind: .decision(.deny, isExpired: false))
        await task.value

        XCTAssertEqual(transport.decisionCalls, [.deny])
    }

    // MARK: - v2.1.114: AskUserQuestion

    func testReplay_v2_1_114_AskUserQuestionAnswerFlow() async throws {
        let transport = MockResponseTransport()
        guard let (task, id) = try await harness.replayActive(
            fixture: "claude-code/v2.1.114/permission-ask.json",
            transport: transport
        ) else {
            XCTFail("Fixture did not produce a pending notification")
            return
        }

        harness.notifications.controlResponseResolver.resolve(
            id: id,
            kind: .answers(["Season?": "Summer"])
        )
        await task.value

        XCTAssertEqual(transport.updatedInputCalls.count, 1)
        let payload = try XCTUnwrap(transport.updatedInputCalls.first)
        let answers = try XCTUnwrap(payload["answers"] as? [String: String])
        XCTAssertEqual(answers["Season?"], "Summer")
    }

    func testReplay_v2_1_114_AskUserQuestionParsesOptions() throws {
        let event = try harness.loadEvent(fixture: "claude-code/v2.1.114/permission-ask.json")
        let request = InteractionRequest(agentEvent: event)

        let questions = try XCTUnwrap(request.parsedQuestions)
        XCTAssertEqual(questions.count, 1)
        XCTAssertEqual(questions[0].question, "Season?")
        XCTAssertEqual(questions[0].header, "Season")
        XCTAssertEqual(questions[0].options.map(\.label), ["Summer", "Winter"])
        XCTAssertEqual(questions[0].options[0].description, "Summer.")
    }

    // MARK: - v2.1.114: Stop event (real capture)

    func testReplay_v2_1_114_StopProducesLifecycleToast() throws {
        try harness.replayEvent(fixture: "claude-code/v2.1.114/stop.json")

        let sessionId = "ec34532f-20cb-4c29-a48c-00930e3da31a"
        _ = sessionId
        let row = try XCTUnwrap(harness.notifications.notifications.first { msg in
            msg.category == .taskCompleted
        })
        XCTAssertEqual(row.category, .taskCompleted)
        XCTAssertEqual(row.body, "Task completed")
    }

    // MARK: - v2.1.114: SessionStart (real capture, source=compact)

    func testReplay_v2_1_114_SessionStartRecordsSessionOnly() throws {
        try harness.replayEvent(fixture: "claude-code/v2.1.114/session-start.json")

        let sessionId = "691f6a02-c471-479d-9671-200bddbf7e38"
        XCTAssertNotNil(harness.sessions.sessions.first { $0.id == sessionId })
        struct SessionProbe: Decodable { var sessionId: String? }
        XCTAssertFalse(harness.notifications.notifications.contains { msg in
            msg.decode(SessionProbe.self)?.sessionId == sessionId
        })
    }

    // MARK: - v2.1.114: Notification (real idle_prompt)

    func testReplay_v2_1_114_IdlePromptDoesNotAutoNotify() throws {
        let before = harness.notifications.notifications.count
        try harness.replayEvent(fixture: "claude-code/v2.1.114/notification-idle.json")

        XCTAssertEqual(harness.notifications.notifications.count, before)
    }

    // MARK: - v2.1.114: TaskCompleted (real capture)

    func testReplay_v2_1_114_TaskCompletedDoesNotAutoNotify() throws {
        let before = harness.notifications.notifications.count
        try harness.replayEvent(fixture: "claude-code/v2.1.114/task-completed.json")

        XCTAssertEqual(harness.notifications.notifications.count, before)
    }

    // MARK: - v2.1.114: PreCompact (real capture)

    func testReplay_v2_1_114_PreCompactRecordsCompactingOnly() throws {
        try harness.replayEvent(fixture: "claude-code/v2.1.114/pre-compact.json")

        let sessionId = "691f6a02-c471-479d-9671-200bddbf7e38"
        XCTAssertEqual(harness.sessions.sessions.first { $0.id == sessionId }?.phase, .compacting)
        XCTAssertFalse(harness.notifications.notifications.contains { $0.title == "Context Compacting" })
    }

    // MARK: - v2.1.114: PreToolUse is telemetry and does NOT produce a row

    func testReplay_v2_1_114_PreToolUseIsTelemetryAndDropped() throws {
        let before = harness.notifications.notifications.count
        try harness.replayEvent(fixture: "claude-code/v2.1.114/pre-tool-use.json")

        XCTAssertEqual(
            harness.notifications.notifications.count,
            before,
            "PreToolUse must not create a notification"
        )
    }

    // MARK: - v2.1.114: SubagentStart is telemetry and does NOT produce a row

    func testReplay_v2_1_114_SubagentStartIsTelemetryAndDropped() throws {
        let before = harness.notifications.notifications.count
        try harness.replayEvent(fixture: "claude-code/v2.1.114/subagent-start.json")

        XCTAssertEqual(
            harness.notifications.notifications.count,
            before,
            "SubagentStart must not create a notification"
        )
    }

    // MARK: - v2.1.114: PreToolUse → PermissionRequest correlation

    func testReplay_v2_1_114_PreToolUseCorrelatesIntoPermissionRequest() async throws {
        // Claude emits PreToolUse (with tool_use_id) then PermissionRequest
        // (without tool_use_id). masko-desktop caches the tool_use_id
        // across that boundary so the permission row knows which tool
        // call it was authorising.
        let preToolUse = try harness.loadEvent(fixture: "claude-code/v2.1.114/pre-tool-use-correlate.json")
        harness.notifications.controlInteractionLifecycle.cachePreToolUse(
            sessionId: preToolUse.sessionId ?? "",
            agentId: preToolUse.agentId,
            toolName: preToolUse.toolName ?? "",
            toolUseId: preToolUse.toolUseId ?? ""
        )

        let transport = MockResponseTransport()
        guard let (task, id) = try await harness.replayActive(
            fixture: "claude-code/v2.1.114/permission-after-pretool.json",
            transport: transport
        ) else {
            XCTFail("Permission fixture did not produce a pending notification")
            return
        }

        let match = try XCTUnwrap(harness.notifications.firstActiveInteractionID(
            sessionId: "corr-session-v2-1-114",
            toolUseId: "toolu_fixture_correlate_v2_1_114"
        ))
        XCTAssertEqual(match.id, id, "PreToolUse correlation should hydrate the tool_use_id")
        XCTAssertFalse(match.matchedEventToolUseId)

        harness.notifications.controlResponseResolver.resolve(id: id, kind: .decision(.allow, isExpired: false))
        await task.value
    }
}
