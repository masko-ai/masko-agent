import XCTest
@testable import masko

@MainActor
final class HermesSystemAppTests: XCTestCase {
    private final class Spy {
        var recordedSessionEvents: [AgentSessionEvent] = []
        var recordedTokenEvents: [AgentEvent] = []
        var lifecycleInputs: [AgentLifecycleInput] = []
        var dismissedForAgents: [(sessionId: String, agentId: String?)] = []
        var dismissedToolUses: [(sessionId: String, toolUseId: String)] = []
        var dismissedToastSessions: [String] = []
        var cleanupStaleCount = 0
    }

    private func makeContext(spy: Spy) -> AppRuntimeContext {
        AppRuntimeContext(
            mascot: MascotContext(),
            interactions: .noop,
            haptics: .noop,
            agent: AgentContext(
                sessions: AgentSessionsContext(record: { event in
                    spy.recordedSessionEvents.append(event)
                }),
                tokens: AgentTokensContext(record: { event in
                    spy.recordedTokenEvents.append(event)
                }),
                permissions: AgentPermissionsContext(
                    cache: { _, _, _, _, _ in },
                    dismissByToolUseId: { sessionId, toolUseId in
                        spy.dismissedToolUses.append((sessionId, toolUseId))
                    },
                    dismissForAgent: { sessionId, agentId in
                        spy.dismissedForAgents.append((sessionId, agentId))
                    },
                    hasActivePermissionRequest: { _ in false },
                    dismissToastsForSession: { sessionId in
                        spy.dismissedToastSessions.append(sessionId)
                    },
                    cleanupStale: {
                        spy.cleanupStaleCount += 1
                    }
                ),
                lifecycle: AgentLifecycleContext { input in
                    spy.lifecycleInputs.append(input)
                }
            )
        )
    }

    func testStopRecordsIdleTokensAndTaskCompletedLifecycle() {
        let spy = Spy()
        let app = AgentSystemApp(spec: .hermes)
        let context = makeContext(spy: spy)

        app.handle(
            event: AgentEvent(
                hookEventName: "Stop",
                sessionId: "hermes-session",
                cwd: "/Users/test/Project",
                source: "hermes",
                inputTokens: 12,
                outputTokens: 4
            ),
            context: context
        )

        XCTAssertEqual(spy.recordedSessionEvents.map(\.kind), [.idle])
        XCTAssertEqual(spy.recordedTokenEvents.count, 1)
        XCTAssertEqual(spy.dismissedForAgents.count, 1)
        XCTAssertEqual(spy.lifecycleInputs.map(\.kind), [.completed])
    }

    func testStopFailureStillEntersLifecycleAsFailure() {
        let spy = Spy()
        let app = AgentSystemApp(spec: .hermes)
        let context = makeContext(spy: spy)

        app.handle(
            event: AgentEvent(
                hookEventName: "StopFailure",
                sessionId: "hermes-session",
                cwd: "/Users/test/Project",
                source: "hermes"
            ),
            context: context
        )

        XCTAssertEqual(spy.lifecycleInputs.map(\.kind), [.failed])
    }
}
