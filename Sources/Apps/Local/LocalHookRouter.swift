import Foundation
import Network

/// Wires ``LocalServer`` hook callbacks to whichever connector is registered
/// for the inbound event's ``AgentEvent/assistantClientKind``.
///
/// The router knows nothing about apps: it asks the
/// ``ConnectorRegistry`` for the connector that owns hooks for this kind
/// of event. Events for known but inactive connectors are ignored without
/// treating them as errors. Unknown events are dropped because only an owning
/// connector and app can give a hook payload business meaning. Unrouted
/// blocking permission hooks are still closed at the transport boundary so
/// the hook sender never waits forever.
@MainActor
final class LocalHookRouter {

    private let localServer: LocalServer
    private let registry: ConnectorRegistry

    init(
        localServer: LocalServer,
        registry: ConnectorRegistry
    ) {
        self.localServer = localServer
        self.registry = registry
    }

    /// Bind `LocalServer.onEventReceived` and `onPermissionRequest` to
    /// dispatch inbound hook payloads through the registry.
    func wire() {
        localServer.onEventReceived = { [weak self] event in
            guard let self else { return }
            Task { @MainActor in
                let route = self.registry.hookRoute(for: event)
                self.record(route: route, event: event)
                if case .active(_, let connector) = route {
                    connector.handleHookEvent(event)
                    // Usage telemetry: a real hook reached the app (throttled
                    // per session so high-frequency hooks don't flood PostHog).
                    AnalyticsService.shared.trackAgentEvent(
                        source: event.analyticsSource,
                        hookEventName: event.hookEventName,
                        sessionId: event.sessionId,
                        assistant: event.assistantDisplayName,
                        assistantClientKind: "\(event.assistantClientKind)"
                    )
                }
            }
        }

        localServer.onPermissionRequest = { [weak self] event, connection in
            guard let self else { return }
            Task { @MainActor in
                let route = self.registry.hookRoute(for: event)
                self.record(route: route, event: event, detail: "permission_request")
                if case .active(_, let connector) = route {
                    connector.handleHookPermission(event: event, connection: connection)
                } else {
                    self.closeUnroutedPermissionHook(event: event, connection: connection)
                }
            }
        }
    }

    private func record(
        route: ConnectorRegistry.HookRoute,
        event: AgentEvent,
        detail: String? = nil
    ) {
        HookDiagnostics.shared.record(.init(
            receivedAt: Date(),
            stage: "hook_router",
            hookEventName: event.hookEventName,
            source: event.source,
            assistantClientKind: "\(event.assistantClientKind)",
            sessionId: event.sessionId,
            route: "/hook",
            connectorId: route.connectorId,
            status: route.diagnosticStatus,
            detail: detail
        ))
    }

    private func closeUnroutedPermissionHook(event: AgentEvent, connection: NWConnection) {
        switch event.assistantClientKind {
        case .codex, .codexCLI, .codexDesktop, .kimiCode, .grokBuild, .openCode, .cursor, .hermes, .unknown:
            HookConnectionTransport(
                connection: connection,
                capabilities: HookConnectionTransport.nativePromptCapabilities
            ).releaseToNativePrompt()
        case .claude:
            HookConnectionTransport(connection: connection).sendDecision(.deny)
        }
    }
}
