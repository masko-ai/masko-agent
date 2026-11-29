import XCTest
@testable import masko

/// The agent lifecycle path: an input is resolved by AgentLifecycleResolver
/// and delivered as a toast and mascot inputs.
@MainActor
final class AppRuntimeAgentLifecycleTests: XCTestCase {
    private var sandbox: TestSandbox!
    private var store: NotificationStore!

    override func setUp() {
        super.setUp()
        sandbox = TestSandbox()
        store = NotificationStore(storageDirectory: sandbox.directory)
    }

    override func tearDown() {
        store.stopTimers()
        store = nil
        sandbox.cleanup()
        sandbox = nil
        super.tearDown()
    }

    func testDeliverRoutesNotificationAndMascotDecisions() throws {
        var published: [(String, ConditionValue)] = []
        var placements: [(MascotPlacementPreference, Bool)] = []
        let mascotControl = AppRuntimeMascotControl(
            publish: { input in
                if let value = input.value {
                    published.append((input.name, value))
                }
            },
            placeMascot: { preference, animated in placements.append((preference, animated)) },
            supportsInput: { _ in true }
        )

        AppRuntimeAgentControl.deliver(
            ControlDecision(
                notificationToast: AgentLifecycleToast(
                    sourceId: "claude-code",
                    title: "Project",
                    body: "Task completed",
                    category: .taskCompleted,
                    sessionId: "session-1",
                    duration: 8
                ),
                mascotRequestedInputs: [
                    MascotRequestedInput(
                        id: "behavior-1",
                        source: "control",
                        target: .behavior(.working),
                        mode: .background,
                        priority: 60
                    )
                ]
            ),
            notificationChannel: ControlSurfaceTestFactory.notificationChannel(for: store),
            mascot: mascotControl.context(for: "test-agent")
        )

        let toast = try XCTUnwrap(store.orderedToasts.first?.notification)
        XCTAssertEqual(toast.title, "Project")
        XCTAssertEqual(toast.category, .taskCompleted)
        XCTAssertTrue(placements.isEmpty)
        XCTAssertTrue(published.containsBoolInput("behavior::working", true))
    }

    func testCompletedInputShowsToastAndCelebrates() throws {
        var visibleContentChangeCount = 0
        let surface = ControlSurfaceTestFactory.interactionSurface(for: store)
        surface.onVisibleContentChanged {
            visibleContentChangeCount += 1
        }
        var published: [MascotInput] = []
        let lifecycle = makeLifecycle { published.append($0) }

        lifecycle.handle(AgentLifecycleInput(
            agentEvent: AgentEvent(
                hookEventName: HookEventType.stop.rawValue,
                sessionId: "session-1",
                cwd: "/Users/test/RuntimeProject",
                reason: "completed"
            ),
            sourceId: "codex",
            hasActivePermissionRequest: false
        ))

        let toast = try XCTUnwrap(store.orderedToasts.first?.notification)
        XCTAssertEqual(toast.title, "RuntimeProject")
        XCTAssertEqual(toast.body, "Task completed")
        XCTAssertEqual(toast.category, .taskCompleted)
        XCTAssertEqual(visibleContentChangeCount, 1)
        let request = try XCTUnwrap(published.first { input in
            input.stage == .requested && input.name == "behavior::celebrate"
        })
        XCTAssertEqual(request.source, "test-agent")
        XCTAssertEqual(request.appId, "test-agent")
        XCTAssertEqual(request.metadata["id"], "agent-lifecycle:session-1:celebrate")
        XCTAssertEqual(request.metadata["priority"], "90.0")
        XCTAssertEqual(request.metadata["mode"], MascotInputMode.interrupt.rawValue)
    }

    func testInterruptedAndFailedInputsShowNoToast() {
        var visibleContentChangeCount = 0
        let surface = ControlSurfaceTestFactory.interactionSurface(for: store)
        surface.onVisibleContentChanged {
            visibleContentChangeCount += 1
        }
        var publishedNames: [String] = []
        let lifecycle = makeLifecycle { publishedNames.append($0.name) }

        lifecycle.handle(AgentLifecycleInput(kind: .interrupted, sessionId: "session-interrupted", source: "codex"))
        lifecycle.handle(AgentLifecycleInput(kind: .failed, sessionId: "session-failed", source: "codex"))

        XCTAssertTrue(store.orderedToasts.isEmpty)
        XCTAssertEqual(visibleContentChangeCount, 0)
        XCTAssertEqual(publishedNames.filter { $0 == "behavior::error" }.count, 2)
    }

    func testActivePermissionRequestSuppressesTheCompletedToast() {
        let lifecycle = makeLifecycle { _ in }

        lifecycle.handle(AgentLifecycleInput(
            kind: .completed,
            sessionId: "session-1",
            source: "codex",
            projectName: "project",
            hasActivePermissionRequest: true
        ))

        XCTAssertTrue(store.orderedToasts.isEmpty)
    }

    func testAgentEventAdapterBuildsLifecycleInput() {
        let input = AgentLifecycleInput(
            agentEvent: AgentEvent(
                hookEventName: HookEventType.stopFailure.rawValue,
                sessionId: "session-failed",
                cwd: "/Users/test/AdapterProject",
                source: "codex"
            ),
            hasActivePermissionRequest: true
        )

        XCTAssertEqual(input.kind, AgentLifecycleInput.Kind.failed)
        XCTAssertEqual(input.sessionId, "session-failed")
        XCTAssertEqual(input.source, "codex")
        XCTAssertEqual(input.projectName, "AdapterProject")
        XCTAssertTrue(input.hasActivePermissionRequest)
    }

    func testAgentEventAdapterMapsLifecycleKinds() {
        XCTAssertEqual(
            AgentLifecycleInput(agentEvent: AgentEvent(
                hookEventName: HookEventType.stop.rawValue,
                reason: "completed"
            ), hasActivePermissionRequest: false).kind,
            AgentLifecycleInput.Kind.completed
        )
        XCTAssertEqual(
            AgentLifecycleInput(agentEvent: AgentEvent(
                hookEventName: HookEventType.stop.rawValue,
                reason: "interrupted"
            ), hasActivePermissionRequest: false).kind,
            AgentLifecycleInput.Kind.interrupted
        )
        XCTAssertEqual(
            AgentLifecycleInput(agentEvent: AgentEvent(
                hookEventName: HookEventType.sessionStart.rawValue
            ), hasActivePermissionRequest: false).kind,
            AgentLifecycleInput.Kind.other
        )
    }

    func testAgentEventAdapterFallbacksStayAtRuntimeBoundary() {
        let agentSourceInput = AgentLifecycleInput(
            agentEvent: AgentEvent(
                hookEventName: HookEventType.stop.rawValue,
                agentId: "subagent-1"
            ),
            hasActivePermissionRequest: false
        )
        let defaultSourceInput = AgentLifecycleInput(
            agentEvent: AgentEvent(hookEventName: HookEventType.stop.rawValue),
            hasActivePermissionRequest: false
        )

        XCTAssertEqual(agentSourceInput.sessionId, "unknown-session")
        XCTAssertEqual(agentSourceInput.source, "subagent-1")
        XCTAssertEqual(defaultSourceInput.source, "agent-lifecycle")
    }

    private func makeLifecycle(publish: @escaping (MascotInput) -> Void) -> AgentLifecycleContext {
        let mascotControl = AppRuntimeMascotControl(
            publish: publish,
            placeMascot: { _, _ in },
            supportsInput: { _ in true }
        )
        return AppRuntimeAgentControl.lifecycleContext(
            notificationChannel: ControlSurfaceTestFactory.notificationChannel(for: store),
            mascot: mascotControl.context(for: "test-agent")
        )
    }
}

private extension Array where Element == (String, ConditionValue) {
    func containsBoolInput(_ name: String, _ expected: Bool) -> Bool {
        contains { inputName, value in
            guard inputName == name,
                  case .bool(let actual) = value else {
                return false
            }
            return actual == expected
        }
    }
}
