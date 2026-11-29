import XCTest
@testable import masko

/// Agent apps say what the agent is doing next to "working": reading while a
/// read tool runs, thinking from a prompt or a tool result until the next
/// tool, neither otherwise.
@MainActor
final class AgentActivityDetailTests: XCTestCase {

    // MARK: - Hook events to session facts

    func testHookEventsMapToReadingThinkingOrNeither() {
        XCTAssertEqual(detail(.preToolUse, tool: "Read"), .reading)
        XCTAssertEqual(detail(.preToolUse, tool: "Grep"), .reading)
        XCTAssertEqual(detail(.preToolUse, tool: "Glob"), .reading)
        XCTAssertEqual(detail(.preToolUse, tool: "LS"), .reading)
        XCTAssertEqual(detail(.preToolUse, tool: "Bash"), .tool(candidates: ["tool:bash"]))
        XCTAssertEqual(detail(.preToolUse, tool: "Edit"), .tool(candidates: ["tool:edit"]))
        XCTAssertEqual(detail(.postToolUse, tool: "Read"), .thinking)
        XCTAssertEqual(detail(.postToolUseFailure, tool: "Bash"), .thinking)
        XCTAssertEqual(detail(.userPromptSubmit), .thinking)
        XCTAssertEqual(detail(.turnStarted), .thinking)
        XCTAssertEqual(detail(.permissionRequest, tool: "Bash"), .other)
        XCTAssertEqual(detail(.stop), .other)
        XCTAssertEqual(detail(.stopFailure), .other)
        XCTAssertEqual(detail(.sessionEnd), .other)
    }

    func testClaudeSessionReadsThenClearsThinksAndStops() {
        let store = SessionStore()
        let sessionId = "detail-\(UUID().uuidString)"
        func record(_ type: HookEventType, tool: String? = nil) -> AgentSessionActivity? {
            let event = AgentEvent(
                hookEventName: type.rawValue,
                sessionId: sessionId,
                cwd: "/tmp/project",
                toolName: tool,
                source: "claude-code"
            )
            if let sessionEvent = AgentEventLifecycleMapper.sessionEvent(from: event, policy: .claudeCode) {
                store.recordSessionEvent(sessionEvent)
            }
            return store.activity(for: .claudeCode).first { $0.sessionId == sessionId }
        }

        XCTAssertEqual(record(.userPromptSubmit)?.detail, .thinking)
        XCTAssertEqual(record(.preToolUse, tool: "Read")?.detail, .reading)
        XCTAssertEqual(record(.preToolUse, tool: "Bash")?.detail, .tool(candidates: ["tool:bash"]), "the next tool clears reading")
        XCTAssertEqual(record(.postToolUse, tool: "Bash")?.detail, .thinking)
        XCTAssertEqual(record(.preToolUse, tool: "Grep")?.detail, .reading)
        XCTAssertEqual(record(.permissionRequest, tool: "Grep")?.detail, .other, "waiting for permission clears it")
        XCTAssertEqual(record(.postToolUse, tool: "Grep")?.detail, .thinking)

        let stopped = record(.stop)
        XCTAssertEqual(stopped?.phase, .idle)
        XCTAssertEqual(stopped?.detail, .other)

        XCTAssertEqual(record(.userPromptSubmit)?.detail, .thinking)
        XCTAssertNil(record(.sessionEnd), "an ended session holds nothing")
        store.endSessions(ids: [sessionId])
    }

    func testCodexToolResultDoesNotReopenASession() {
        let event = AgentEvent(
            hookEventName: HookEventType.postToolUse.rawValue,
            sessionId: "codex-1",
            cwd: "/tmp/project",
            toolName: "shell",
            source: "codex-cli"
        )

        XCTAssertNil(AgentEventLifecycleMapper.sessionEvent(from: event, policy: .codex))
        XCTAssertEqual(
            AgentEventLifecycleMapper.sessionEvent(
                from: AgentEvent(
                    hookEventName: HookEventType.userPromptSubmit.rawValue,
                    sessionId: "codex-1",
                    source: "codex-cli"
                ),
                policy: .codex
            )?.activityDetail,
            .thinking
        )
    }

    // MARK: - Session facts to mascot requests

    func testAgentAppHoldsTheDetailActionNextToWorking() throws {
        let fixture = DetailFixture(appId: "claude-code")
        let controller = AgentSessionBehaviorController(reportsActivityDetail: true)
        controller.start(context: fixture.context)

        fixture.send([AgentSessionActivity(sessionId: "s1", phase: .running, detail: .thinking)])
        XCTAssertEqual(Set(fixture.control.activeRequests.map(\.name)), ["behavior::working", "action::thinking"])
        XCTAssertEqual(fixture.control.resolvedWinner?.family, .working)
        let detail = try XCTUnwrap(fixture.control.activeRequests.first { $0.actionName != nil })
        XCTAssertEqual(detail.source, "claude-code")
        XCTAssertEqual(detail.dedupeKey, "session:s1:activity.detail")
        XCTAssertEqual(detail.priority, AgentSessionBehaviorController.detailPriority)
        XCTAssertEqual(detail.inputLifetime, .held)
        let workingId = fixture.control.activeRequests.first { $0.family == .working }?.id

        fixture.send([AgentSessionActivity(sessionId: "s1", phase: .running, detail: .reading)])
        XCTAssertEqual(Set(fixture.control.activeRequests.map(\.name)), ["behavior::working", "action::reading"])
        XCTAssertEqual(
            fixture.control.activeRequests.first { $0.family == .working }?.id,
            workingId,
            "a tool change does not resubmit working"
        )

        fixture.send([AgentSessionActivity(sessionId: "s1", phase: .running, detail: .other)])
        XCTAssertEqual(fixture.control.activeRequests.map(\.name), ["behavior::working"])

        fixture.send([AgentSessionActivity(sessionId: "s1", phase: .running, detail: .thinking)])
        fixture.send([AgentSessionActivity(sessionId: "s1", phase: .idle)])
        XCTAssertTrue(fixture.control.activeRequests.isEmpty, "a stop clears working and the detail")

        fixture.send([AgentSessionActivity(sessionId: "s1", phase: .running, detail: .reading)])
        controller.stop()
        XCTAssertTrue(fixture.control.activeRequests.isEmpty)
    }

    func testOtherAgentAppsKeepSendingOnlyWorking() {
        let fixture = DetailFixture(appId: "cursor")
        let controller = AgentSessionBehaviorController()
        controller.start(context: fixture.context)

        fixture.send([AgentSessionActivity(sessionId: "c1", phase: .running, detail: .reading)])

        XCTAssertEqual(fixture.control.activeRequests.map(\.name), ["behavior::working"])
        controller.stop()
    }

    // MARK: - Helpers

    private func detail(_ type: HookEventType, tool: String? = nil) -> AgentSessionActivity.Detail {
        AgentEventLifecycleMapper.activityDetail(for: AgentEvent(
            hookEventName: type.rawValue,
            sessionId: "s1",
            toolName: tool,
            source: "claude-code"
        ))
    }
}

@MainActor
private final class DetailFixture {
    let control: AppRuntimeMascotControl
    let context: AppRuntimeContext
    private let feed = DetailFeed()

    init(appId: String) {
        let control = AppRuntimeMascotControl(
            publish: { _ in },
            placeMascot: { _, _ in },
            supportsInput: { _ in true }
        )
        self.control = control
        let sessions = AgentSessionsContext(
            record: { _ in },
            currentActivity: { [feed] in feed.current },
            observeActivity: { [feed] callback in
                feed.observer = callback
                return AgentSessionActivitySubscription(id: UUID())
            },
            stopObservingActivity: { [feed] _ in
                feed.observer = nil
            }
        )
        context = AppRuntimeContext(
            mascot: control.context(for: appId),
            interactions: .noop,
            haptics: .noop,
            agent: AgentContext(
                sessions: sessions,
                tokens: .noop,
                permissions: .noop,
                lifecycle: .noop
            )
        )
    }

    func send(_ activity: [AgentSessionActivity]) {
        feed.current = activity
        feed.observer?(activity)
    }
}

@MainActor
private final class DetailFeed {
    var current: [AgentSessionActivity] = []
    var observer: (([AgentSessionActivity]) -> Void)?
}
