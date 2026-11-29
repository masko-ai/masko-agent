import Testing
import Foundation
@testable import masko

// MARK: - Test app that records what the runtime delivered to it

@MainActor
private final class RecordingSystemApp: MaskoSystemApp {
    let id = "recording-app"

    let subscriptions: [MaskoAppSubscription]

    private(set) var inputCalls: [(name: String, value: ConditionValue)] = []
    private(set) var connectorEventCalls: [(event: AgentEvent, connectorId: String)] = []
    private(set) var connectorInteractionCalls: [(interaction: ConnectorInteraction, connectorId: String)] = []

    init(subscriptions: [MaskoAppSubscription]) {
        self.subscriptions = subscriptions
    }

    func isAvailable() -> Bool { true }
    func start(context: AppRuntimeContext) throws {}
    func stop() {}

    func onInput(_ name: String, value: ConditionValue, context: AppRuntimeContext) {
        inputCalls.append((name, value))
    }
    func onConnectorEvent(_ event: AgentEvent, from connectorId: String, context: AppRuntimeContext) {
        connectorEventCalls.append((event, connectorId))
    }
    func onConnectorInteraction(_ interaction: ConnectorInteraction, from connectorId: String, context: AppRuntimeContext) async {
        connectorInteractionCalls.append((interaction, connectorId))
    }
}

// MARK: - DeclarativeSubscriptionTests

/// Verifies that subscriptions declared in `subscriptions` are
/// auto-wired by the runtime AND that the runtime's calls dispatch
/// **dynamically** to the concrete app's method (not the protocol-extension
/// default). Static-dispatch on a protocol existential would silently
/// no-op — exactly the regression that broke permission UI overlay.
@Suite("DeclarativeSubscriptions")
@MainActor
struct DeclarativeSubscriptionTests {

    private func makeBus() -> (EventBus, TestSandbox) {
        let sandbox = TestSandbox()
        let notifications = NotificationStore(storageDirectory: sandbox.directory)
        let sessions = SessionStore()
        let bus = ControlSurfaceTestFactory.eventBus(notifications: notifications, sessions: sessions)
        return (bus, sandbox)
    }

    // MARK: - Manifest .input → onInput is called via dynamic dispatch

    @Test("declared .input subscription routes to onInput on the concrete app")
    func inputSubscriptionDispatches() throws {
        let app = RecordingSystemApp(subscriptions: [.input("system::battery")])

        let manager = AppRuntimeManager()
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        try manager.start(bus: bus)

        bus.publish(MascotInput(stage: .raw, name: "system::battery", value: .number(15)))
        bus.publish(MascotInput(stage: .raw, name: "system::other", value: .bool(true)))   // not subscribed

        #expect(app.inputCalls.count == 1)
        #expect(app.inputCalls.first?.name == "system::battery")
    }

    // MARK: - Manifest .connector → onConnectorEvent is called via dynamic dispatch

    @Test("declared .connector subscription routes to onConnectorEvent on the concrete app")
    func connectorEventSubscriptionDispatches() throws {
        let app = RecordingSystemApp(subscriptions: [.connector("test-conn")])

        let registry = ConnectorRegistry()
        let stubConnector = StubConnector(id: "test-conn")
        registry.register(stubConnector)

        let manager = AppRuntimeManager(connectorRegistry: registry)
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        try manager.start(bus: bus)

        // Fire an event from the connector — should reach the app's onConnectorEvent.
        stubConnector.fireEvent(AgentEvent(hookEventName: "SessionStart"))

        #expect(app.connectorEventCalls.count == 1)
        #expect(app.connectorEventCalls.first?.event.hookEventName == "SessionStart")
        #expect(app.connectorEventCalls.first?.connectorId == "test-conn")
    }

    // MARK: - Manifest .interaction → onConnectorInteraction is called via dynamic dispatch
    //
    // This is the exact path used by Claude Code permission prompts. If
    // dispatch goes to the protocol-extension default no-op, permissions
    // silently disappear — which was the regression this test guards against.

    @Test("declared .interaction subscription routes to onConnectorInteraction on the concrete app")
    func connectorInteractionSubscriptionDispatches() async throws {
        let app = RecordingSystemApp(subscriptions: [.interaction("test-conn")])

        let registry = ConnectorRegistry()
        let stubConnector = StubConnector(id: "test-conn")
        let otherConnector = StubConnector(id: "other-conn")
        registry.register(stubConnector)
        registry.register(otherConnector)

        let manager = AppRuntimeManager(connectorRegistry: registry)
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        try manager.start(bus: bus)

        // Fire an interaction — should reach the app's onConnectorInteraction.
        let event = AgentEvent(hookEventName: "PermissionRequest")
        let interaction = ConnectorInteraction(
            sourceId: "test-conn",
            request: InteractionRequest(agentEvent: event),
            transport: NoOpResponseTransport()
        )
        await stubConnector.fireInteraction(interaction)

        #expect(app.connectorInteractionCalls.count == 1,
                "Manifest .interaction must route through dynamic dispatch to the concrete onConnectorInteraction; the protocol extension's no-op default must NOT win.")
        #expect(app.connectorInteractionCalls.first?.connectorId == "test-conn")
    }

    @Test("unclaimed connector interaction closes its transport")
    func unclaimedConnectorInteractionClosesTransport() async throws {
        let registry = ConnectorRegistry()
        let stubConnector = StubConnector(id: "test-conn")
        let otherConnector = StubConnector(id: "other-conn")
        registry.register(stubConnector)
        registry.register(otherConnector)

        let transport = TrackingResponseTransport()
        let interaction = ConnectorInteraction(
            sourceId: "test-conn",
            request: InteractionRequest(agentEvent: AgentEvent(hookEventName: "PermissionRequest")),
            transport: transport
        )
        await stubConnector.fireInteraction(interaction)

        #expect(transport.cancelCount == 1)
    }

    @Test("unclaimed native-prompt interaction releases instead of cancelling")
    func unclaimedNativePromptInteractionReleases() async throws {
        let registry = ConnectorRegistry()
        let stubConnector = StubConnector(id: "test-conn")
        registry.register(stubConnector)

        let transport = TrackingNativePromptTransport()
        let interaction = ConnectorInteraction(
            sourceId: "test-conn",
            request: InteractionRequest(agentEvent: AgentEvent(hookEventName: "PermissionRequest")),
            transport: transport
        )
        await stubConnector.fireInteraction(interaction)

        #expect(transport.releaseCount == 1)
        #expect(transport.cancelCount == 0)
    }

    @Test("connector registry publishes one normalized task-start edge")
    func connectorRegistryPublishesNormalizedTaskStartInput() async {
        let registry = ConnectorRegistry()
        let stubConnector = StubConnector(id: "test-conn")
        var publishedInputs: [MascotInput] = []

        registry.setRawInputPublisher { input in
            publishedInputs.append(input)
        }
        registry.register(stubConnector)

        stubConnector.fireEvent(AgentEvent(hookEventName: "PreToolUse"))
        #expect(publishedInputs.isEmpty)

        stubConnector.fireEvent(AgentEvent(hookEventName: "UserPromptSubmit"))
        try? await Task.sleep(for: .milliseconds(20))

        #expect(publishedInputs.map(\.name) == [
            ConnectorRegistry.agentTaskStartedInput,
            ConnectorRegistry.agentTaskStartedInput
        ])
        #expect(publishedInputs.map(\.source) == ["test-conn", "test-conn"])
        #expect(publishedInputs.map { $0.value?.boolValue } == [true, false])
        #expect(publishedInputs.allSatisfy { $0.stage == .raw })
    }

    // MARK: - Auto-detach: declared subscriptions are torn down on manager.stop()

    @Test("manager.stop() detaches declared subscriptions")
    func managerStopDetaches() throws {
        let app = RecordingSystemApp(subscriptions: [.input("test::value")])

        let manager = AppRuntimeManager()
        manager.register(app)

        let (bus, sandbox) = makeBus()
        defer { sandbox.cleanup() }

        try manager.start(bus: bus)

        bus.publish(MascotInput(stage: .raw, name: "test::value", value: .bool(true)))
        #expect(app.inputCalls.count == 1)

        manager.stop()

        bus.publish(MascotInput(stage: .raw, name: "test::value", value: .bool(false)))
        #expect(app.inputCalls.count == 1, "stop() must auto-detach the input subscription")
    }
}

// MARK: - Helpers

@MainActor
private final class StubConnector: AgentEventConnector, InteractionConnector {
    let id: String
    var onEvent: ((AgentEvent) -> Void)?
    var onInteraction: ((ConnectorInteraction) async -> Void)?

    init(id: String) { self.id = id }

    func start() throws {}
    func stop() {}

    func fireEvent(_ event: AgentEvent) { onEvent?(event) }
    func fireInteraction(_ interaction: ConnectorInteraction) async {
        await onInteraction?(interaction)
    }
}

@MainActor
private final class NoOpResponseTransport: @preconcurrency ResponseTransport {
    let capabilities: Set<ResponseCapability> = []
    let isAlive: Bool = true
    func sendDecision(_ decision: PermissionDecision) {}
    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {}
    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {}
    func sendChoice(label: String?, text: String?) {}
    func cancel() {}
    func onRemoteClose(_ handler: @escaping () -> Void) {}
}

private final class TrackingResponseTransport: ResponseTransport {
    let capabilities: Set<ResponseCapability> = []
    var isAlive: Bool { cancelCount == 0 }
    private(set) var cancelCount = 0

    func sendDecision(_ decision: PermissionDecision) {}
    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {}
    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {}
    func sendChoice(label: String?, text: String?) {}
    func cancel() { cancelCount += 1 }
    func onRemoteClose(_ handler: @escaping () -> Void) {}
}

private final class TrackingNativePromptTransport: ResponseTransport, NativePromptReleasing {
    let capabilities: Set<ResponseCapability> = [.openTerminal]
    var isAlive: Bool { cancelCount == 0 }
    private(set) var cancelCount = 0
    private(set) var releaseCount = 0

    func sendDecision(_ decision: PermissionDecision) {}
    func sendAllowWithUpdatedInput(_ updatedInput: [String: Any]) {}
    func sendAllowWithUpdatedPermissions(_ permissions: [[String: Any]]) {}
    func sendChoice(label: String?, text: String?) {}
    func cancel() { cancelCount += 1 }
    func onRemoteClose(_ handler: @escaping () -> Void) {}
    func releaseToNativePrompt() { releaseCount += 1 }
}
