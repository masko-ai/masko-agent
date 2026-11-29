import Foundation
import Network

/// First-class adapter to an external system.
///
/// A `Connector` is the runtime object an app subscribes to. It owns the
/// transport (hook listener, log tail, webhook receiver, etc.) and exposes
/// only the capabilities it can honestly produce.
///
/// Connectors do not take an ``EventBus`` reference. Routing into apps and
/// Control is the registry/runtime responsibility, not the connector's.
@MainActor
protocol Connector: AnyObject {

    /// Stable, lowercase, hyphenated identifier.
    /// Apps reference connectors by this id in their subscriptions.
    var id: String { get }

    /// Begin producing payloads. The registry installs capability callbacks
    /// before calling this.
    func start() throws

    /// Tear down the underlying transport.
    func stop()
}

/// Connector capability for agent-hook event streams.
@MainActor
protocol AgentEventConnector: Connector {
    /// Single sink for outbound agent events. The registry replaces this with
    /// a fan-out closure that forwards to every subscriber.
    var onEvent: ((AgentEvent) -> Void)? { get set }
}

/// Connector capability for active user interactions.
@MainActor
protocol InteractionConnector: Connector {
    /// Single sink for outbound interactions (permission prompts, asks).
    /// The registry replaces this with a fan-out closure.
    var onInteraction: ((ConnectorInteraction) async -> Void)? { get set }
}

extension InteractionConnector {
    /// Hands an interaction to the registry without blocking the caller.
    func present(_ request: InteractionRequest, transport: ResponseTransport) {
        let interaction = ConnectorInteraction(sourceId: id, request: request, transport: transport)
        Task { @MainActor in
            await onInteraction?(interaction)
        }
    }

    /// Presents a hook the agent holds open until Masko answers or releases
    /// it. `capabilities` says whether Masko may answer in the background.
    func presentHeldHook(
        _ event: AgentEvent,
        connection: NWConnection,
        capabilities: Set<ResponseCapability>
    ) {
        present(
            InteractionRequest(agentEvent: event),
            transport: HookConnectionTransport(connection: connection, capabilities: capabilities)
        )
    }

    /// Presents a card the user can only answer in the agent's terminal:
    /// choosing it focuses the terminal the event came from.
    func presentTerminalFallback(
        for event: AgentEvent,
        focus: TerminalFocusChannel,
        maxLifetime: TimeInterval = 5 * 60,
        prefersNewestCodex: Bool = false
    ) {
        let target = TerminalFocusTarget(
            terminalPid: event.terminalPid,
            shellPid: event.shellPid,
            projectDir: event.cwd,
            sessionId: event.sessionId,
            source: event.source,
            prefersNewestInteractiveCodexProcess: prefersNewestCodex
        )
        let transport = TerminalFallbackTransport(
            event: event,
            maxLifetime: maxLifetime,
            openTerminalHandler: { [weak focus] in
                focus?.focusTerminalFallback(target: target)
            }
        )
        present(InteractionRequest(agentEvent: event), transport: transport)
    }
}

/// Connector capability for local `/hook` payloads.
@MainActor
protocol LocalHookConnector: AgentEventConnector, InteractionConnector {
    /// Return true when this connector owns the hook payload.
    func acceptsHook(_ event: AgentEvent) -> Bool

    /// Forward a non-blocking hook payload.
    func handleHookEvent(_ event: AgentEvent)

    /// Forward a blocking hook permission request.
    func handleHookPermission(event: AgentEvent, connection: NWConnection)
}
