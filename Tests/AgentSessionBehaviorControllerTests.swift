import XCTest
@testable import masko

@MainActor
final class AgentSessionBehaviorControllerTests: XCTestCase {
    func testAppOwnsWorkingWaitingAndClearForItsSession() {
        let fixture = Fixture(appId: "codex")
        let controller = AgentSessionBehaviorController()
        controller.start(context: fixture.context)

        fixture.send([AgentSessionActivity(sessionId: "s1", phase: .running)])
        XCTAssertEqual(fixture.control.activeRequests.count, 1)
        XCTAssertEqual(fixture.control.resolvedWinner?.family, .working)
        XCTAssertEqual(fixture.control.resolvedWinner?.source, "codex")
        XCTAssertEqual(fixture.control.resolvedWinner?.appId, "codex")
        XCTAssertEqual(fixture.control.resolvedWinner?.dedupeKey, "session:s1:activity")

        fixture.send([AgentSessionActivity(sessionId: "s1", phase: .compacting)])
        XCTAssertEqual(fixture.control.activeRequests.count, 1)
        XCTAssertEqual(fixture.control.resolvedWinner?.family, .waiting)
        XCTAssertEqual(fixture.control.resolvedWinner?.priority, 64)

        fixture.send([AgentSessionActivity(sessionId: "s1", phase: .idle)])
        XCTAssertTrue(fixture.control.activeRequests.isEmpty)

        controller.stop()
    }

    func testConcurrentAgentAppsKeepIndependentRequestsAndWaitingWins() {
        let control = AppRuntimeMascotControl(
            publish: { _ in },
            placeMascot: { _, _ in },
            supportsInput: { _ in true }
        )
        let codex = Fixture(appId: "codex", control: control)
        let claude = Fixture(appId: "claude-code", control: control)
        let codexController = AgentSessionBehaviorController()
        let claudeController = AgentSessionBehaviorController()
        codexController.start(context: codex.context)
        claudeController.start(context: claude.context)

        codex.send([AgentSessionActivity(sessionId: "codex-1", phase: .running)])
        claude.send([AgentSessionActivity(sessionId: "claude-1", phase: .compacting)])

        XCTAssertEqual(control.activeRequests.count, 2)
        XCTAssertEqual(Set(control.activeRequests.compactMap(\.appId)), ["codex", "claude-code"])
        XCTAssertEqual(control.resolvedWinner?.family, .waiting)
        XCTAssertEqual(control.resolvedWinner?.appId, "claude-code")

        claude.send([AgentSessionActivity(sessionId: "claude-1", phase: .idle)])
        XCTAssertEqual(control.activeRequests.count, 1)
        XCTAssertEqual(control.resolvedWinner?.family, .working)
        XCTAssertEqual(control.resolvedWinner?.appId, "codex")

        codexController.stop()
        claudeController.stop()
    }

    func testStopUnsubscribesAndClearsOwnedRequests() {
        let fixture = Fixture(appId: "cursor")
        let controller = AgentSessionBehaviorController()
        controller.start(context: fixture.context)
        fixture.send([AgentSessionActivity(sessionId: "cursor-1", phase: .running)])

        controller.stop()

        XCTAssertTrue(fixture.control.activeRequests.isEmpty)
        XCTAssertNil(fixture.observer)
    }
}

@MainActor
private final class Fixture {
    let control: AppRuntimeMascotControl
    let context: AppRuntimeContext
    private let feed = ActivityFeed()
    var observer: (([AgentSessionActivity]) -> Void)? { feed.observer }

    init(appId: String, control: AppRuntimeMascotControl? = nil) {
        let control = control ?? AppRuntimeMascotControl(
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
private final class ActivityFeed {
    var current: [AgentSessionActivity] = []
    var observer: (([AgentSessionActivity]) -> Void)?
}
