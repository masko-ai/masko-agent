import Testing
import Foundation
import Network
@testable import masko

// MARK: - LocalHookRouterTests

/// Tests for ``LocalHookRouter/wire()``.
///
/// Verifies that inbound hook payloads are dispatched via the
/// ``ConnectorRegistry`` rather than hardcoded references to specific
/// system apps.
///
/// Routing rules:
/// - Event whose ``AgentEvent/assistantClientKind`` matches a registered
///   hook connector → that connector's `handleHookEvent` is called.
/// - No matching connector → drop, because only the owning app can interpret
///   connector facts and submit Control requests.
@Suite("LocalHookRouter")
@MainActor
struct LocalHookRouterTests {

    // MARK: - Test stub connector

    /// Minimal `Connector` that records every call into it. Used to verify
    /// that ``LocalHookRouter`` resolves connectors via the registry instead
    /// of holding direct app references.
    final class RecordingConnector: LocalHookConnector {
        let id: String
        let acceptsHooks: Bool

        var hookEvents: [AgentEvent] = []
        var hookPermissionEvents: [AgentEvent] = []

        var onEvent: ((AgentEvent) -> Void)?
        var onInteraction: ((ConnectorInteraction) async -> Void)?

        init(id: String, acceptsHookEvents: Bool = true) {
            self.id = id
            self.acceptsHooks = acceptsHookEvents
        }

        func start() throws {}
        func stop() {}

        func acceptsHook(_ event: AgentEvent) -> Bool {
            guard acceptsHooks else { return false }
            switch event.assistantClientKind {
            case .claude:
                return id == "claude-code-hooks"
            case .codex, .codexCLI, .codexDesktop:
                return id == "codex-hooks"
            case .kimiCode:
                return id == "kimi-code-hooks"
            case .grokBuild:
                return id == "grok-build-hooks"
            case .openCode:
                return id == "opencode-plugin"
            case .cursor:
                return id == "cursor-hooks"
            case .hermes:
                return id == "hermes"
            case .unknown:
                return false
            }
        }

        func handleHookEvent(_ event: AgentEvent) {
            hookEvents.append(event)
        }

        func handleHookPermission(event: AgentEvent, connection: NWConnection) {
            hookPermissionEvents.append(event)
        }
    }

    // MARK: - Helpers

    private func makeBus() -> (EventBus, TestSandbox) {
        let sandbox = TestSandbox()
        let notifications = NotificationStore(storageDirectory: sandbox.directory)
        let sessions = SessionStore()
        let bus = ControlSurfaceTestFactory.eventBus(notifications: notifications, sessions: sessions)
        return (bus, sandbox)
    }

    /// Build a router + its dependencies. The registry is shared so the test
    /// can register stub connectors before triggering callbacks.
    private func makeRouter() -> (LocalHookRouter, LocalServer, ConnectorRegistry) {
        let localServer = LocalServer()
        let registry = ConnectorRegistry()
        let router = LocalHookRouter(
            localServer: localServer,
            registry: registry
        )
        return (router, localServer, registry)
    }

    private func makeConnectionPair() async throws -> (server: NWConnection, client: NWConnection, listener: NWListener) {
        let listener = try NWListener(using: .tcp, on: .any)
        return try await withCheckedThrowingContinuation { continuation in
            let pairState = HookConnectionPairState()

            listener.newConnectionHandler = { serverConnection in
                serverConnection.start(queue: .global(qos: .userInitiated))
                guard let client = pairState.takeClientForResume() else { return }
                continuation.resume(returning: (serverConnection, client, listener))
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard let port = listener.port,
                          let connection = pairState.makeClientIfNeeded(port: port) else { return }
                    connection.start(queue: .global(qos: .userInitiated))
                case .failed(let error):
                    guard pairState.takeFailureResume() else { return }
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: .global(qos: .userInitiated))
        }
    }

    private func receiveHTTPResponse(from connection: NWConnection) async -> String {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                continuation.resume(returning: data.flatMap { String(data: $0, encoding: .utf8) } ?? "")
            }
        }
    }

    // MARK: - wire() installs callbacks

    @Test("wire() sets onEventReceived on the local server")
    func wireInstallsOnEventReceived() {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, _) = makeRouter()
        #expect(localServer.onEventReceived == nil)
        router.wire()
        #expect(localServer.onEventReceived != nil)
    }

    @Test("wire() sets onPermissionRequest on the local server")
    func wireInstallsOnPermissionRequest() {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, _) = makeRouter()
        #expect(localServer.onPermissionRequest == nil)
        router.wire()
        #expect(localServer.onPermissionRequest != nil)
    }

    @Test("permission hook routes to registered connector")
    func permissionHookRoutesToRegisteredConnector() async throws {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, registry) = makeRouter()
        let connector = RecordingConnector(id: "claude-code-hooks")
        registry.register(connector)
        _ = registry.acquire(connectorId: connector.id, ownerId: "test-app")
        router.wire()

        let connection = NWConnection(
            host: NWEndpoint.Host("127.0.0.1"),
            port: NWEndpoint.Port(rawValue: 9)!,
            using: .tcp
        )
        localServer.onPermissionRequest?(
            AgentEvent(hookEventName: "PermissionRequest"),
            connection
        )
        await Task.yield()

        #expect(connector.hookPermissionEvents.count == 1)
    }

    @Test("unmatched permission hook is closed")
    func unmatchedPermissionHookIsClosed() async throws {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, _) = makeRouter()
        router.wire()

        let pair = try await makeConnectionPair()
        defer {
            pair.server.cancel()
            pair.client.cancel()
            pair.listener.cancel()
        }

        localServer.onPermissionRequest?(
            AgentEvent(hookEventName: "PermissionRequest"),
            pair.server
        )
        let response = await receiveHTTPResponse(from: pair.client)

        #expect(response.contains("403 Forbidden"))
        #expect(response.contains("\"behavior\":\"deny\""))
    }

    // MARK: - Claude routing

    @Test("claude event with no claude connector is dropped")
    func claudeEventDropsWithoutConnector() async throws {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, _) = makeRouter()
        router.wire()

        let claudeEvent = AgentEvent(hookEventName: "SessionStart")
        localServer.onEventReceived?(claudeEvent)
        await Task.yield()

        #expect(localServer.onEventReceived != nil)
    }

    @Test("claude event with registered claude connector routes there, not to the bus")
    func claudeEventRoutesToRegisteredConnector() async throws {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, registry) = makeRouter()
        let connector = RecordingConnector(id: "claude-code-hooks")
        registry.register(connector)
        _ = registry.acquire(connectorId: connector.id, ownerId: "test-app")
        router.wire()

        let claudeEvent = AgentEvent(hookEventName: "SessionStart")
        localServer.onEventReceived?(claudeEvent)
        await Task.yield()

        #expect(connector.hookEvents.count == 1)
    }

    @Test("real Claude SessionStart routes to Claude once hook-sender tags it")
    func taggedClaudeSessionStartRoutesToClaudeConnector() async throws {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, registry) = makeRouter()
        let connector = RecordingConnector(id: "claude-code-hooks")
        registry.register(connector)
        _ = registry.acquire(connectorId: connector.id, ownerId: "test-app")
        router.wire()

        // Claude Code puts its own `source` (startup/resume/clear/compact) in
        // SessionStart, so the installer must pass `--source claude-code`.
        // hook-sender then keeps Claude's value as `upstream_source`.
        #expect(HookInstaller.claude.extraArgs == ["--source", "claude-code"])
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/claude-code/v2.1.114/session-start.json")
        var payload = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any]
        )
        #expect(payload["source"] as? String == "compact")
        payload["upstream_source"] = payload["source"]
        payload["source"] = "claude-code"
        let event = try JSONDecoder().decode(
            AgentEvent.self,
            from: JSONSerialization.data(withJSONObject: payload)
        )

        localServer.onEventReceived?(event)
        await Task.yield()

        #expect(connector.hookEvents.map(\.hookEventName) == ["SessionStart"])
    }

    // MARK: - Codex routing

    /// Claude syncs account plugins into Claude Code, so a user who kept the
    /// old Masko Cowork plugin still sends `claude-cowork` hooks from Claude
    /// Code sessions. Claude Code's own hooks already deliver those turns.
    @Test("old Cowork plugin hook is dropped, not routed to Claude")
    func oldCoworkPluginHookIsDropped() async throws {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, registry) = makeRouter()
        let connector = RecordingConnector(id: "claude-code-hooks")
        registry.register(connector)
        _ = registry.acquire(connectorId: connector.id, ownerId: "test-app")
        router.wire()

        let event = AgentEvent(hookEventName: "UserPromptSubmit", source: "claude-cowork")
        #expect(registry.hookRoute(for: event).diagnosticStatus == "dropped_unknown")
        localServer.onEventReceived?(event)
        await Task.yield()

        #expect(connector.hookEvents.isEmpty)
    }

    @Test("codex event with no codex connector is dropped")
    func codexEventDropsWhenUnregistered() async throws {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, _) = makeRouter()
        router.wire()

        let codexEvent = AgentEvent(hookEventName: "Stop", source: "codex-cli")
        localServer.onEventReceived?(codexEvent)
        await Task.yield()

        #expect(localServer.onEventReceived != nil)
    }

    @Test("registered but inactive Codex connector is distinct from unknown")
    func inactiveCodexConnectorHasExplicitRoute() {
        let (_, localServer, registry) = makeRouter()
        defer { localServer.stop() }
        let connector = RecordingConnector(id: "codex-hooks")
        registry.register(connector)

        let codexRoute = registry.hookRoute(for: AgentEvent(
            hookEventName: "Stop",
            source: "codex-cli"
        ))
        guard case .inactive(let connectorId) = codexRoute else {
            Issue.record("Expected inactive Codex route")
            return
        }
        #expect(connectorId == connector.id)

        let unknownRoute = registry.hookRoute(for: AgentEvent(
            hookEventName: "Stop",
            source: "masko-verifier-unknown"
        ))
        guard case .unknown = unknownRoute else {
            Issue.record("Expected unknown route")
            return
        }
    }

    @Test("codex event with registered codex connector routes there")
    func codexEventRoutesToRegisteredConnector() async throws {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, registry) = makeRouter()
        let connector = RecordingConnector(id: "codex-hooks")
        registry.register(connector)
        _ = registry.acquire(connectorId: connector.id, ownerId: "test-app")
        router.wire()

        for source in ["codex-cli", "codex"] {
            localServer.onEventReceived?(
                AgentEvent(hookEventName: "PreToolUse", source: source)
            )
        }
        await Task.yield()

        #expect(connector.hookEvents.count == 2)
    }

    @Test("Kimi event routes only to the Kimi connector")
    func kimiEventRoutesToRegisteredConnector() async throws {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, registry) = makeRouter()
        let kimi = RecordingConnector(id: "kimi-code-hooks")
        let codex = RecordingConnector(id: "codex-hooks")
        registry.register(kimi)
        registry.register(codex)
        _ = registry.acquire(connectorId: kimi.id, ownerId: "kimi-app")
        _ = registry.acquire(connectorId: codex.id, ownerId: "codex-app")
        router.wire()

        localServer.onEventReceived?(
            AgentEvent(hookEventName: "TurnStarted", source: "kimi-code")
        )
        await Task.yield()

        #expect(kimi.hookEvents.count == 1)
        #expect(codex.hookEvents.isEmpty)
    }

    @Test("Grok event routes only to the Grok connector")
    func grokEventRoutesToRegisteredConnector() async throws {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, registry) = makeRouter()
        let grok = RecordingConnector(id: "grok-build-hooks")
        let codex = RecordingConnector(id: "codex-hooks")
        registry.register(grok)
        registry.register(codex)
        _ = registry.acquire(connectorId: grok.id, ownerId: "grok-app")
        _ = registry.acquire(connectorId: codex.id, ownerId: "codex-app")
        router.wire()

        localServer.onEventReceived?(
            AgentEvent(hookEventName: "SessionStart", source: "grok-build")
        )
        await Task.yield()

        #expect(grok.hookEvents.count == 1)
        #expect(codex.hookEvents.isEmpty)
    }

    @Test("unknown explicit source does not route to claude connector")
    func unknownSourceDoesNotRouteToClaudeConnector() async throws {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, registry) = makeRouter()
        let connector = RecordingConnector(id: "claude-code-hooks")
        registry.register(connector)
        _ = registry.acquire(connectorId: connector.id, ownerId: "test-app")
        router.wire()

        localServer.onEventReceived?(
            AgentEvent(hookEventName: "SessionStart", source: "masko-cloud")
        )
        localServer.onEventReceived?(
            AgentEvent(hookEventName: "SessionStart", source: "cursor")
        )
        await Task.yield()

        #expect(connector.hookEvents.isEmpty)
    }

    @Test("multiple claude events are each forwarded to the registered connector")
    func multipleClaudeEventsAllForwarded() async throws {
        let (bus, sandbox) = makeBus()
        defer { bus.stopAll(); sandbox.cleanup() }

        let (router, localServer, registry) = makeRouter()
        let connector = RecordingConnector(id: "claude-code-hooks")
        registry.register(connector)
        _ = registry.acquire(connectorId: connector.id, ownerId: "test-app")
        router.wire()

        for name in ["Start", "ToolUse", "Stop"] {
            localServer.onEventReceived?(AgentEvent(hookEventName: name))
        }
        await Task.yield()

        #expect(connector.hookEvents.count == 3)
    }
}

private final class HookConnectionPairState: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false
    private var client: NWConnection?

    func makeClientIfNeeded(port: NWEndpoint.Port) -> NWConnection? {
        lock.lock()
        defer { lock.unlock() }
        guard client == nil else { return nil }
        let connection = NWConnection(
            host: NWEndpoint.Host("127.0.0.1"),
            port: port,
            using: .tcp
        )
        client = connection
        return connection
    }

    func takeClientForResume() -> NWConnection? {
        lock.lock()
        defer { lock.unlock() }
        guard !didResume, let client else { return nil }
        didResume = true
        return client
    }

    func takeFailureResume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !didResume else { return false }
        didResume = true
        return true
    }
}
