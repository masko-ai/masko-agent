import Foundation
import Network
@testable import masko

/// Protocol-replay harness. Loads recorded Claude Code hook JSON
/// payloads from `Tests/Fixtures/claude-code/<version>/` and plays
/// them through a real ``EventBus`` + ``NotificationStore`` pair,
/// exposing helper methods that tests use to assert on the downstream
/// behaviour.
///
/// What this harness does NOT do: bind a real TCP listener. The
/// `LocalServer` class is responsible for decoding the HTTP wire, and
/// the `HTTPRoutesCodableTests` + `PlumbingIntegrationTests` cover
/// that decode path. This harness starts one step deeper, at the
/// AgentEvent boundary, so fixtures exercise the same path Claude
/// Code would hit after network parsing.
///
/// Adding a new fixture version:
/// 1. Drop the JSON in `Tests/Fixtures/claude-code/vN/`.
/// 2. Add an `XCTestCase` method in `E2EReplayTests` that calls
///    `harness.replay(fixture: "vN/<name>.json", …)`.
@MainActor
final class E2EHarness {
    let notifications: NotificationStore
    let sessions: SessionStore
    let bus: EventBus
    let sandbox: TestSandbox
    private let mascotControl: AppRuntimeMascotControl
    private let claudeCodeApp = AgentSystemApp(spec: .claudeCode)
    private let codexApp = AgentSystemApp(spec: .codex)
    private var appContexts: [String: AppRuntimeContext] = [:]
    var onAgentEvent: ((AgentEvent) -> Void)?

    /// Store-level facts the full-flow tests assert on.
    var hasRunningAgentSession: Bool {
        sessions.activeSessions.contains { $0.phase == .running }
    }

    /// A pending permission or elicitation blocks the agent until answered.
    var agentNeedsAttention: Bool {
        notifications.pending.contains { $0.category == .permissionRequest || $0.category == .elicitationDialog }
    }

    init() {
        self.sandbox = TestSandbox()
        // SessionStore persists sessions.json via LocalStorage (process-
        // wide static, redirected to $TMPDIR during XCTest). Wipe any
        // leftover state from a previous test in the same process so
        // every test starts with an empty SessionStore.
        let sessionsFile = LocalStorage.appSupportDir.appendingPathComponent("sessions.json")
        try? FileManager.default.removeItem(at: sessionsFile)

        self.notifications = NotificationStore(storageDirectory: sandbox.directory)
        self.sessions = SessionStore()
        let eventBus = ControlSurfaceTestFactory.eventBus(notifications: notifications, sessions: sessions)
        self.bus = eventBus
        self.mascotControl = AppRuntimeMascotControl(
            publish: { input in eventBus.publish(input) },
            placeMascot: { _, _ in },
            supportsInput: { _ in true }
        )
    }

    func shutdown() {
        claudeCodeApp.stop()
        codexApp.stop()
        bus.stopAll()
        notifications.stopTimers()
        sessions.stopTimers()
        sandbox.cleanup()
    }

    // MARK: - Fixture loading

    enum FixtureError: Error {
        case notFound(String)
        case decodeFailed(String, Error)
    }

    /// Load and decode a fixture JSON file into an ``AgentEvent``.
    /// Fixture path is relative to `Tests/Fixtures/`.
    func loadEvent(fixture relativePath: String) throws -> AgentEvent {
        let url = fixtureURL(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw FixtureError.notFound(relativePath)
        }
        let data = try Data(contentsOf: url)
        do {
            return try JSONDecoder().decode(AgentEvent.self, from: data)
        } catch {
            throw FixtureError.decodeFailed(relativePath, error)
        }
    }

    private func fixtureURL(_ relativePath: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(relativePath)")
    }

    // MARK: - Replay primitives

    /// Replay a raw agent event through the owning system app.
    func replayEvent(fixture: String) throws {
        let event = try loadEvent(fixture: fixture)
        publishEvent(event)
    }

    func publishEvent(_ event: AgentEvent) {
        routeEventToOwningApp(event)
        onAgentEvent?(event)
    }

    /// Replay an active event through `bus.interact(_:)` with the
    /// supplied transport. Returns the notification id and the
    /// spawned task — resolve the notification through the store to
    /// unblock the task, then `await task.value`.
    func replayActive(
        fixture: String,
        transport: ResponseTransport
    ) async throws -> (task: Task<Void, Never>, id: UUID)? {
        let event = try loadEvent(fixture: fixture)
        return await publishActive(event, transport: transport)
    }

    func publishActive(
        _ event: AgentEvent,
        transport: ResponseTransport
    ) async -> (task: Task<Void, Never>, id: UUID)? {
        routeEventToOwningApp(event)
        onAgentEvent?(event)

        let interaction = ConnectorInteraction(
            sourceId: "claude-code",
            request: InteractionRequest(agentEvent: event),
            transport: transport
        )
        let task = Task { @MainActor in
            if self.isCodexEvent(event) {
                await self.codexApp.onConnectorInteraction(
                    interaction,
                    from: "codex-hooks",
                    context: self.appContext(for: "codex")
                )
            } else {
                await self.claudeCodeApp.onConnectorInteraction(
                    interaction,
                    from: "claude-code-hooks",
                    context: self.appContext(for: "claude-code")
                )
            }
        }

        for _ in 0..<500 {
            if let msg = notifications.pendingMessage(for: event) {
                return (task, msg.id)
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        task.cancel()
        return nil
    }

    /// Route a real ``CodexSource`` into the harness: passive events reach
    /// the Codex app like registry fan-out does, and interactions reach its
    /// `onConnectorInteraction`, so session-log fixtures replay end to end.
    func attach(_ source: CodexSource) {
        source.onEvent = { [weak self] event in
            self?.publishEvent(event)
        }
        source.onInteraction = { [weak self] interaction in
            guard let self else { return }
            await self.codexApp.onConnectorInteraction(
                interaction,
                from: "codex-hooks",
                context: self.appContext(for: "codex")
            )
        }
    }

    private func routeEventToOwningApp(_ event: AgentEvent) {
        if isCodexEvent(event) {
            codexApp.handle(event: event, context: appContext(for: "codex"))
        } else {
            claudeCodeApp.handle(event: event, context: appContext(for: "claude-code"))
        }
    }

    private func isCodexEvent(_ event: AgentEvent) -> Bool {
        guard let source = event.source?.lowercased() else { return false }
        return source.contains("codex")
    }

    private func appContext(for appId: String) -> AppRuntimeContext {
        if let context = appContexts[appId] {
            return context
        }
        let ports = bus.runtimeControlPorts
        let notificationChannel = ports.notificationChannel
        let interactionLifecycle = ports.interactionLifecycle
        let permissions = AgentPermissionsContext(
            cache: { sessionId, agentId, toolName, toolUseId, _ in
                interactionLifecycle.cachePreToolUse(
                    sessionId: sessionId,
                    agentId: agentId,
                    toolName: toolName,
                    toolUseId: toolUseId
                )
            },
            dismissByToolUseId: { sessionId, toolUseId in
                interactionLifecycle.dismissByToolUseId(sessionId: sessionId, toolUseId: toolUseId)
            },
            dismissForAgent: { sessionId, agentId in
                interactionLifecycle.dismissForAgent(sessionId: sessionId, agentId: agentId)
            },
            hasActivePermissionRequest: { sessionId in
                interactionLifecycle.hasActiveInteraction(sessionId: sessionId)
            },
            dismissToastsForSession: { sessionId in
                notificationChannel.dismissToastsForSession(sessionId)
            },
            cleanupStale: {
                interactionLifecycle.cleanupStaleInteractions()
            }
        )
        let lifecycle = AppRuntimeAgentControl.lifecycleContext(
            notificationChannel: notificationChannel,
            mascot: mascotControl.context(for: appId)
        )
        let agent = AgentContext(
            sessions: AgentSessionsContext(
                record: { [weak sessions] event in
                    sessions?.recordSessionEvent(event)
                },
                currentActivity: { [weak sessions] in
                    guard let source = AgentSource(appId: appId) else { return [] }
                    return sessions?.activity(for: source) ?? []
                },
                observeActivity: { [weak sessions] observer in
                    guard let sessions,
                          let source = AgentSource(appId: appId) else {
                        return .placeholder()
                    }
                    let id = sessions.observePhases {
                        observer(sessions.activity(for: source))
                    }
                    return AgentSessionActivitySubscription(id: id)
                },
                stopObservingActivity: { [weak sessions] subscription in
                    sessions?.removePhaseObserver(subscription.id)
                }
            ),
            tokens: AgentTokensContext(record: { _ in }),
            permissions: permissions,
            lifecycle: lifecycle
        )
        let context = AppRuntimeContext(
            mascot: mascotControl.context(for: appId),
            interactions: InteractionsContext(request: { [bus] interaction in await bus.interact(interaction) }),
            haptics: .noop,
            agent: agent
        )
        appContexts[appId] = context
        if appId == codexApp.id {
            try? codexApp.start(context: context)
        } else if appId == claudeCodeApp.id {
            try? claudeCodeApp.start(context: context)
        }
        return context
    }
}

extension NotificationStore {
    /// The pending card an agent event opened, by event id or session id.
    func pendingMessage(for event: AgentEvent) -> NotificationMessage? {
        pending.first { msg in
            if let id = msg.decode(ClaudePermissionPayload.self)?.eventId, id == event.id {
                return true
            }
            if let sid = msg.decode(ClaudeElicitationPayload.self)?.sessionId, sid == event.sessionId {
                return true
            }
            return false
        }
    }
}
