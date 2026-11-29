import Testing
import Foundation
@testable import masko

// MARK: - Fake system app for tests

/// A controllable ``MaskoSystemApp`` test double.
///
/// Lets tests configure availability, capture start/stop calls, and inspect
/// what ``AppRuntimeContext`` was passed to ``start(context:)``.
@MainActor
private final class FakeMaskoSystemApp: MaskoSystemApp {
    let id: String
    private let available: Bool
    let subscriptions: [MaskoAppSubscription]
    private let startError: Error?
    private let onStart: ((AppRuntimeContext) -> Void)?

    private(set) var didStart = false
    private(set) var didStop = false
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var availabilityCheckCount = 0
    private(set) var receivedContext: AppRuntimeContext?
    private(set) var inputCalls: [(name: String, value: ConditionValue)] = []

    init(
        id: String,
        available: Bool = true,
        subscriptions: [MaskoAppSubscription] = [],
        startError: Error? = nil,
        onStart: ((AppRuntimeContext) -> Void)? = nil
    ) {
        self.id = id
        self.available = available
        self.subscriptions = subscriptions
        self.startError = startError
        self.onStart = onStart
    }

    func isAvailable() -> Bool {
        availabilityCheckCount += 1
        return available
    }

    func start(context: AppRuntimeContext) throws {
        receivedContext = context
        didStart = true
        startCount += 1
        if let startError {
            throw startError
        }
        onStart?(context)
    }

    func stop() {
        didStop = true
        stopCount += 1
    }

    func onInput(_ name: String, value: ConditionValue, context: AppRuntimeContext) {
        inputCalls.append((name, value))
    }
}

private enum FakeAppStartError: Error {
    case boom
}

@MainActor
private final class AgentContextOnStartSystemApp: MaskoAgentSystemApp {
    let id = "agent-context-app"

    let subscriptions: [MaskoAppSubscription] = []

    func start(context: AppRuntimeContext) throws {
        context.agent.sessions.record(AgentSessionEvent(
            sessionId: "agent-session",
            kind: .running,
            source: .claudeCode
        ))
    }

    func stop() {}
}

@MainActor
private final class LifecycleConnectorStub: AgentEventConnector, InteractionConnector {
    let id: String
    var onEvent: ((AgentEvent) -> Void)?
    var onInteraction: ((ConnectorInteraction) async -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    init(id: String) { self.id = id }
    func start() throws { startCount += 1 }
    func stop() { stopCount += 1 }
}

// MARK: - AppRuntimeManagerTests

/// Tests for ``AppRuntimeManager``.
///
/// Covers registration, start (available vs. unavailable apps), stop, and
/// the ingestion-status static helper.
@Suite("AppRuntimeManager")
@MainActor
struct AppRuntimeManagerTests {

    // MARK: - Helpers

    private func makeBus() -> (EventBus, TestSandbox) {
        let sandbox = TestSandbox()
        let notifications = NotificationStore(storageDirectory: sandbox.directory)
        let sessions = SessionStore()
        let bus = ControlSurfaceTestFactory.eventBus(notifications: notifications, sessions: sessions)
        return (bus, sandbox)
    }

    // MARK: - Register + start

    @Test("register then start calls start(context:) on available apps")
    func registerAndStartCallsStartOnAvailableApps() throws {
        let manager = AppRuntimeManager()
        let app = FakeMaskoSystemApp(id: "available-app", available: true)
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer {
            bus.stopAll()
            sandbox.cleanup()
        }

        try manager.start(bus: bus)

        #expect(app.didStart)
        #expect(app.receivedContext != nil)
    }

    @Test("only agent integrations receive the privileged agent context")
    func agentContextUsesExplicitRuntimeTier() throws {
        var recordedSessionIds: [String] = []
        let manager = AppRuntimeManager(
            recordSession: { recordedSessionIds.append($0.sessionId) }
        )
        manager.register(AgentContextOnStartSystemApp())
        manager.register(FakeMaskoSystemApp(
            id: "ordinary-app",
            onStart: { context in
                context.agent.sessions.record(AgentSessionEvent(
                    sessionId: "ordinary-session",
                    kind: .running,
                    source: .claudeCode
                ))
            }
        ))

        let (bus, sandbox) = makeBus()
        defer {
            manager.stop()
            bus.stopAll()
            sandbox.cleanup()
        }

        try manager.start(bus: bus)

        #expect(recordedSessionIds == ["agent-session"])
    }

    @Test("built-in agent integrations declare the privileged tier and their connector ownership")
    func builtInAgentArchitectureIsExplicit() {
        let apps: [any MaskoSystemApp] = [
            AgentSystemApp(spec: .claudeCode),
            AgentSystemApp(spec: .codex),
            AgentSystemApp(spec: .cursor),
            AgentSystemApp(spec: .hermes),
        ]
        let expectedConnectorByAppId = [
            "claude-code": "claude-code-hooks",
            "codex": "codex-hooks",
            "cursor": "cursor-hooks",
            "hermes": "hermes",
        ]

        #expect(Set(apps.map { $0.id }) == Set(expectedConnectorByAppId.keys))
        for app in apps {
            let connectorId = expectedConnectorByAppId[app.id]
            #expect(app is any MaskoAgentSystemApp)
            #expect(connectorId != nil)
            if let connectorId {
                #expect(app.subscriptions.contains(.connector(connectorId)))
            }
        }

        let ordinaryApps: [any MaskoSystemApp] = [
            MaskoCoreSystemApp(),
        ]
        #expect(ordinaryApps.allSatisfy { !($0 is any MaskoAgentSystemApp) })
    }

    @Test("Claude connector events reach the privileged session recorder through runtime wiring")
    func claudeConnectorEventRecordsSessionThroughManager() throws {
        let registry = ConnectorRegistry()
        let connector = LifecycleConnectorStub(id: "claude-code-hooks")
        registry.register(connector)
        var recordedEvents: [AgentSessionEvent] = []
        let manager = AppRuntimeManager(
            recordSession: { recordedEvents.append($0) },
            connectorRegistry: registry
        )
        manager.register(AgentSystemApp(spec: .claudeCode))

        let (bus, sandbox) = makeBus()
        defer {
            manager.stop()
            bus.stopAll()
            sandbox.cleanup()
        }

        try manager.start(bus: bus)
        connector.onEvent?(AgentEvent(
            hookEventName: HookEventType.userPromptSubmit.rawValue,
            sessionId: "claude-runtime-session",
            source: "claude-code"
        ))

        #expect(recordedEvents.map(\.sessionId) == ["claude-runtime-session"])
        #expect(recordedEvents.map(\.kind) == [.running])
    }

    // MARK: - Unavailable apps are skipped

    @Test("unavailable apps are not started")
    func unavailableAppsAreSkipped() throws {
        let manager = AppRuntimeManager()
        let unavailable = FakeMaskoSystemApp(id: "unavailable", available: false)
        let available   = FakeMaskoSystemApp(id: "available",   available: true)
        manager.register(unavailable)
        manager.register(available)

        let (bus, sandbox) = makeBus()
        defer {
            bus.stopAll()
            sandbox.cleanup()
        }

        try manager.start(bus: bus)

        #expect(!unavailable.didStart)
        #expect(available.didStart)
    }

    // MARK: - runningApps

    @Test("runningApps reflects only started apps")
    func runningAppsReflectsStartedAppsOnly() throws {
        let manager = AppRuntimeManager()
        let a = FakeMaskoSystemApp(id: "app-a", available: true)
        let b = FakeMaskoSystemApp(id: "app-b", available: false)
        let c = FakeMaskoSystemApp(id: "app-c", available: true)
        manager.register(a)
        manager.register(b)
        manager.register(c)

        let (bus, sandbox) = makeBus()
        defer {
            bus.stopAll()
            sandbox.cleanup()
        }

        try manager.start(bus: bus)

        let ids = manager.runningApps.map(\.id)
        #expect(ids.contains("app-a"))
        #expect(!ids.contains("app-b"))
        #expect(ids.contains("app-c"))
        #expect(manager.runningApps.count == 2)
    }

    @Test("runningApps is empty before start()")
    func runningAppsEmptyBeforeStart() {
        let manager = AppRuntimeManager()
        manager.register(FakeMaskoSystemApp(id: "any"))
        #expect(manager.runningApps.isEmpty)
    }

    // MARK: - Stop

    @Test("stop() calls stop() on all running apps")
    func stopCallsStopOnAllRunningApps() throws {
        let manager = AppRuntimeManager()
        let a = FakeMaskoSystemApp(id: "app-a")
        let b = FakeMaskoSystemApp(id: "app-b")
        manager.register(a)
        manager.register(b)

        let (bus, sandbox) = makeBus()
        defer { sandbox.cleanup() }

        try manager.start(bus: bus)
        manager.stop()

        #expect(a.didStop)
        #expect(b.didStop)
        #expect(manager.runningApps.isEmpty)
    }

    @Test("stop() before start() does not crash")
    func stopBeforeStartIsIdempotent() {
        let manager = AppRuntimeManager()
        manager.register(FakeMaskoSystemApp(id: "any"))
        manager.stop() // Should be a no-op
    }

    @Test("stop() called twice does not crash")
    func stopTwiceIsIdempotent() throws {
        let manager = AppRuntimeManager()
        manager.register(FakeMaskoSystemApp(id: "any"))

        let (bus, sandbox) = makeBus()
        defer { sandbox.cleanup() }

        try manager.start(bus: bus)
        manager.stop()
        manager.stop() // Second call: no-op
    }

    // MARK: - Double-start guard

    @Test("double start(bus:) does not start an app twice")
    func doubleStartIsIdempotentPerApp() throws {
        let manager = AppRuntimeManager()
        let app = FakeMaskoSystemApp(id: "guarded-app")
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer {
            bus.stopAll()
            sandbox.cleanup()
        }

        try manager.start(bus: bus)
        #expect(app.didStart)
        #expect(manager.runningApps.count == 1)

        // Second call must be a no-op for the already-running app.
        try manager.start(bus: bus)
        #expect(manager.runningApps.count == 1,
            "runningApps must not grow on a repeated start(bus:)")
    }

    @Test("repeated start skips running apps before availability checks")
    func repeatedStartSkipsRunningAppsBeforeAvailabilityChecks() throws {
        let manager = AppRuntimeManager()
        let app = FakeMaskoSystemApp(id: "guarded-app")
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer {
            bus.stopAll()
            sandbox.cleanup()
        }

        try manager.start(bus: bus)
        let availabilityChecksAfterFirstStart = app.availabilityCheckCount

        try manager.start(bus: bus)

        #expect(app.startCount == 1)
        #expect(app.availabilityCheckCount == availabilityChecksAfterFirstStart)
    }

    @Test("start(bus:) rejects a different bus while apps are running")
    func startWithDifferentBusThrowsWhileRunning() throws {
        let manager = AppRuntimeManager()
        let app = FakeMaskoSystemApp(id: "guarded-app")
        manager.register(app)

        let (firstBus, firstSandbox) = makeBus()
        let (secondBus, secondSandbox) = makeBus()
        defer {
            manager.stop()
            firstBus.stopAll()
            secondBus.stopAll()
            firstSandbox.cleanup()
            secondSandbox.cleanup()
        }

        try manager.start(bus: firstBus)

        do {
            try manager.start(bus: secondBus)
            Issue.record("Expected start(bus:) with a different bus to throw")
        } catch let error as AppRuntimeManagerError {
            #expect(error == .alreadyStartedWithDifferentBus)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(manager.runningApps.count == 1)
    }

    @Test("repeated start with same bus keeps existing mascot control")
    func repeatedStartKeepsExistingMascotControl() throws {
        let manager = AppRuntimeManager()
        let app = FakeMaskoSystemApp(id: "guarded-app")
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer {
            bus.stopAll()
            sandbox.cleanup()
        }

        var resolvedWorkingInputs: [Bool] = []
        let token = bus.subscribe(stage: .resolved, name: MascotBehaviorFamily.working.inputName) { input in
            if case let .bool(value) = input.value {
                resolvedWorkingInputs.append(value)
            }
        }
        defer { bus.unsubscribe(token) }

        try manager.start(bus: bus)
        try manager.start(bus: bus)

        let mascot = try #require(app.receivedContext?.mascot)
        _ = mascot.behavior(
            .working,
            priority: 60,
            mode: .background,
            key: "test"
        )
        manager.stop()

        #expect(resolvedWorkingInputs.contains(true))
        #expect(resolvedWorkingInputs.contains(false))
    }

    @Test("failed start detaches managed input subscriptions")
    func failedStartDetachesManagedInputSubscriptions() throws {
        let manager = AppRuntimeManager()
        let app = FakeMaskoSystemApp(
            id: "failing-app",
            subscriptions: [.input("test::value")],
            startError: FakeAppStartError.boom
        )
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer {
            bus.stopAll()
            sandbox.cleanup()
        }

        do {
            try manager.start(bus: bus)
            Issue.record("Expected app start failure")
        } catch FakeAppStartError.boom {
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        bus.publish(MascotInput(stage: .raw, name: "test::value", value: .number(1)))

        #expect(manager.runningApps.isEmpty)
        #expect(app.inputCalls.isEmpty)
    }

    @Test("one app owns one connector lease across multiple subscriptions")
    func connectorLeaseIsDistinctPerAppAndConnector() throws {
        let registry = ConnectorRegistry()
        let connector = LifecycleConnectorStub(id: "shared-agent")
        registry.register(connector)
        let manager = AppRuntimeManager(connectorRegistry: registry)
        let app = FakeMaskoSystemApp(
            id: "agent-app",
            subscriptions: [.connector(connector.id), .interaction(connector.id)]
        )
        manager.register(app)
        let (bus, sandbox) = makeBus()
        defer {
            manager.stop()
            bus.stopAll()
            sandbox.cleanup()
        }

        try manager.start(bus: bus)
        #expect(connector.startCount == 1)
        #expect(registry.ownerCount(connectorId: connector.id) == 1)

        #expect(registry.subscriberCount(connectorId: connector.id) == 2)

        manager.stop()
        #expect(connector.stopCount == 1)
        #expect(registry.ownerCount(connectorId: connector.id) == 0)
    }

    @Test("failed app startup never acquires a connector lease")
    func failedStartLeavesNoConnectorLease() throws {
        let registry = ConnectorRegistry()
        let connector = LifecycleConnectorStub(id: "failed-agent")
        registry.register(connector)
        let manager = AppRuntimeManager(connectorRegistry: registry)
        manager.register(FakeMaskoSystemApp(
            id: "failing-agent-app",
            subscriptions: [.connector(connector.id)],
            startError: FakeAppStartError.boom
        ))
        let (bus, sandbox) = makeBus()
        defer {
            bus.stopAll()
            sandbox.cleanup()
        }

        do {
            try manager.start(bus: bus)
            Issue.record("Expected app start failure")
        } catch FakeAppStartError.boom {
        }

        #expect(connector.startCount == 0)
        #expect(registry.ownerCount(connectorId: connector.id) == 0)
        #expect(registry.subscriberCount(connectorId: connector.id) == 0)
    }

    @Test("register with duplicate id is ignored")
    func registerDuplicateIdIsNoop() throws {
        let manager = AppRuntimeManager()
        let first  = FakeMaskoSystemApp(id: "same-id")
        let second = FakeMaskoSystemApp(id: "same-id")
        manager.register(first)
        manager.register(second)

        let (bus, sandbox) = makeBus()
        defer {
            bus.stopAll()
            sandbox.cleanup()
        }

        try manager.start(bus: bus)

        #expect(first.didStart)
        #expect(!second.didStart, "second registration with same id must not start")
        #expect(manager.runningApps.count == 1)
    }

    @Test("stop() clears registeredApps so a bare start(bus:) after stop is a no-op")
    func stopClearsRegisteredAppsPreventingStaleRestart() throws {
        let manager = AppRuntimeManager()
        let app = FakeMaskoSystemApp(id: "any")
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { sandbox.cleanup() }

        try manager.start(bus: bus)
        manager.stop()

        // After stop(), registeredApps is cleared. Calling start(bus:) again
        // without re-registering must produce no running apps.
        try manager.start(bus: bus)
        #expect(manager.runningApps.isEmpty,
            "start(bus:) after stop() without re-registering must produce no running apps")
    }

}
