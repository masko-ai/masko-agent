import Foundation
import Network

struct ConnectorLease: Hashable, Sendable {
    let connectorId: String
    let ownerId: String
}

/// Hub that owns ``Connector`` instances and fans their events out to
/// any number of subscribers.
///
/// ## Why a registry?
///
/// Before this layer existed, every external integration was bound 1:1 to
/// the system app that owned its source. The registry decouples the two:
///
/// - **Connectors** are registered once and own their transport lifecycle.
/// - **Apps** subscribe by connector id, receive events, and may unsubscribe.
/// - One connector can have many subscribers; one app can subscribe to many
///   connectors.
///
/// ## Threading
///
/// `@MainActor` to match ``EventBus`` and the rest of the apps layer.
@MainActor
final class ConnectorRegistry {

    enum HookRoute {
        case active(connectorId: String, connector: any LocalHookConnector)
        case inactive(connectorId: String)
        case unknown

        var diagnosticStatus: String {
            switch self {
            case .active:
                return "routed"
            case .inactive:
                return "ignored_inactive"
            case .unknown:
                return "dropped_unknown"
            }
        }

        var stateName: String {
            switch self {
            case .active:
                return "active"
            case .inactive:
                return "inactive"
            case .unknown:
                return "unknown"
            }
        }

        var connectorId: String? {
            switch self {
            case .active(let connectorId, _):
                return connectorId
            case .inactive(let connectorId):
                return connectorId
            case .unknown:
                return nil
            }
        }
    }

    // MARK: - Storage

    private struct Handler {
        let id: UUID
        let onEvent: ((AgentEvent) -> Void)?
        let onInteraction: ((ConnectorInteraction) async -> Void)?
    }

    private var connectors: [String: any Connector] = [:]
    private var connectorOrder: [String] = []
    private var activeConnectorIds: Set<String> = []
    private var leaseOwners: [String: Set<String>] = [:]
    private var handlers: [String: [Handler]] = [:]
    private var publishRawInput: ((MascotInput) -> Void)?

    init(publishRawInput: ((MascotInput) -> Void)? = nil) {
        self.publishRawInput = publishRawInput
    }

    /// Install the app/runtime raw-input sink. Connectors still only emit
    /// decoded facts; the registry wraps those facts as raw ``MascotInput``
    /// values so logging and app subscriptions share one path.
    func setRawInputPublisher(_ publishRawInput: ((MascotInput) -> Void)?) {
        self.publishRawInput = publishRawInput
    }

    // MARK: - Registration

    /// Register a connector. Sets its `onEvent` / `onInteraction` callbacks
    /// to fan-out closures so any future subscriber sees its events.
    /// Calling `register` with a duplicate id replaces an inactive, undemanded
    /// entry. Active or demanded connectors keep their established identity.
    func register(_ connector: any Connector) {
        if connectors[connector.id] != nil {
            guard leaseOwners[connector.id, default: []].isEmpty,
                  !activeConnectorIds.contains(connector.id) else {
                NSLog("[ConnectorRegistry] rejected replacement for demanded connector '\(connector.id)'")
                return
            }
        } else {
            connectorOrder.append(connector.id)
        }
        connectors[connector.id] = connector

        let connectorId = connector.id
        if let agentConnector = connector as? any AgentEventConnector {
            agentConnector.onEvent = { [weak self] event in
                guard let self else { return }
                if event.eventType == .userPromptSubmit {
                    self.publishAgentTaskStarted(source: connectorId)
                }
                let connectorHandlers = self.handlers[connectorId] ?? []
                HookDiagnostics.shared.record(.init(
                    receivedAt: Date(),
                    stage: "connector_fanout",
                    hookEventName: event.hookEventName,
                    source: event.source,
                    assistantClientKind: "\(event.assistantClientKind)",
                    sessionId: event.sessionId,
                    route: nil,
                    connectorId: connectorId,
                    status: connectorHandlers.isEmpty ? "no_subscribers" : "delivered_to_subscribers",
                    detail: "subscriber_count=\(connectorHandlers.count)"
                ))
                for handler in connectorHandlers {
                    handler.onEvent?(event)
                }
            }
        }

        if let interactionConnector = connector as? any InteractionConnector {
            interactionConnector.onInteraction = { [weak self] interaction in
                guard let self else { return }
                let snapshot = self.handlers[connectorId] ?? []
                let subscribers = snapshot.compactMap(\.onInteraction)
                HookDiagnostics.shared.record(.init(
                    receivedAt: Date(),
                    stage: "connector_interaction_fanout",
                    hookEventName: nil,
                    source: interaction.request.source,
                    assistantClientKind: nil,
                    sessionId: interaction.request.sessionId,
                    route: nil,
                    connectorId: connectorId,
                    status: subscribers.isEmpty ? "no_subscribers" : "delivered_to_subscribers",
                    detail: "subscriber_count=\(subscribers.count)"
                ))
                guard !subscribers.isEmpty else {
                    NSLog("[ConnectorRegistry] connector '\(connectorId)' produced an unclaimed interaction; closing transport")
                    if interaction.transport.usesNativePromptHandoff {
                        interaction.transport.releaseNativePromptIfSupported()
                        return
                    }
                    interaction.transport.cancel()
                    return
                }
                for (index, onInteraction) in subscribers.enumerated() {
                    // A later subscriber never gets a request an earlier one
                    // already answered: it would show a card nobody can
                    // answer (invariant I29).
                    guard index == 0 || interaction.transport.isAlive else { break }
                    await onInteraction(interaction)
                }
            }
        }
    }

    /// The one app input every agent's prompt submission becomes.
    static let agentTaskStartedInput = "agent::taskStarted"

    /// Turn provider-specific prompt events into the one public App input.
    /// The false delivery releases the edge so the next submitted prompt can
    /// produce a new rising edge. Apps should act only on the true value.
    private func publishAgentTaskStarted(source: String) {
        let name = Self.agentTaskStartedInput
        publishRawInput?(MascotInput(
            stage: .raw,
            name: name,
            value: .bool(true),
            source: source
        ))
        DispatchQueue.main.async { [weak self] in
            self?.publishRawInput?(MascotInput(
                stage: .raw,
                name: name,
                value: .bool(false),
                source: source
            ))
        }
    }

    /// Look up a connector by id. Returns `nil` if not registered.
    func connector(id: String) -> (any Connector)? {
        connectors[id]
    }

    func isActive(connectorId: String) -> Bool {
        activeConnectorIds.contains(connectorId)
    }

    /// Resolve active delivery, an intentionally inactive owner, or a genuinely
    /// unknown hook kind. Keeping these states distinct prevents a paused app
    /// from looking like a broken integration.
    ///
    /// Used by ``LocalHookRouter`` to dispatch shared `/hook` payloads
    /// without hardcoding concrete app types.
    func hookRoute(for event: AgentEvent) -> HookRoute {
        var inactiveConnectorId: String?
        for id in connectorOrder {
            guard let connector = connectors[id] as? any LocalHookConnector else { continue }
            guard connector.acceptsHook(event) else { continue }
            if activeConnectorIds.contains(id) {
                return .active(connectorId: connector.id, connector: connector)
            }
            inactiveConnectorId = inactiveConnectorId ?? id
        }
        if let inactiveConnectorId {
            return .inactive(connectorId: inactiveConnectorId)
        }
        return .unknown
    }

    var registeredConnectorIds: [String] { connectorOrder }

    // MARK: - Lifecycle

    /// Record one app's demand for a connector. Handler subscriptions remain a
    /// separate fan-out concern and never affect this owner count.
    @discardableResult
    func acquire(connectorId: String, ownerId: String) -> ConnectorLease? {
        guard let connector = connectors[connectorId] else {
            NSLog("[ConnectorRegistry] ignored demand for unknown connector '\(connectorId)' owner='\(ownerId)'")
            return nil
        }

        let lease = ConnectorLease(connectorId: connectorId, ownerId: ownerId)
        leaseOwners[connectorId, default: []].insert(ownerId)
        guard !activeConnectorIds.contains(connectorId) else { return lease }

        do {
            try connector.start()
            activeConnectorIds.insert(connectorId)
            #if DEBUG
            PerfMonitor.shared.track(.connectorLeaseStart)
            #endif
        } catch {
            #if DEBUG
            PerfMonitor.shared.track(.connectorLeaseStartFailure)
            #endif
            NSLog("[ConnectorRegistry] connector '\(connectorId)' failed to start for owner demand: \(error)")
        }
        assertLeasesBalance()
        return lease
    }

    /// A running connector always has an owner (invariant I38).
    private func assertLeasesBalance() {
        assert(
            activeConnectorIds.allSatisfy { !(leaseOwners[$0] ?? []).isEmpty },
            "an active connector has no lease owner"
        )
    }

    func release(_ lease: ConnectorLease) {
        guard var owners = leaseOwners[lease.connectorId],
              owners.remove(lease.ownerId) != nil else { return }

        if owners.isEmpty {
            leaseOwners.removeValue(forKey: lease.connectorId)
            if activeConnectorIds.remove(lease.connectorId) != nil {
                connectors[lease.connectorId]?.stop()
                #if DEBUG
                PerfMonitor.shared.track(.connectorLeaseStop)
                #endif
            }
        } else {
            leaseOwners[lease.connectorId] = owners
        }
        assertLeasesBalance()
    }

    /// Retry only connectors that still have live app demand. This is an
    /// explicit recovery path, never a polling timer.
    func retryInactiveDemandedConnectors() {
        for connectorId in connectorOrder {
            guard !leaseOwners[connectorId, default: []].isEmpty,
                  !activeConnectorIds.contains(connectorId),
                  let connector = connectors[connectorId] else { continue }
            do {
                try connector.start()
                activeConnectorIds.insert(connectorId)
                #if DEBUG
                PerfMonitor.shared.track(.connectorLeaseStart)
                #endif
            } catch {
                #if DEBUG
                PerfMonitor.shared.track(.connectorLeaseStartFailure)
                #endif
                NSLog("[ConnectorRegistry] connector '\(connectorId)' retry failed: \(error)")
            }
        }
    }

    func ownerCount(connectorId: String) -> Int {
        leaseOwners[connectorId]?.count ?? 0
    }

    /// Stop every registered connector.
    func stopAll() {
        for id in connectorOrder.reversed() where activeConnectorIds.contains(id) {
            connectors[id]?.stop()
        }
        activeConnectorIds.removeAll()
        leaseOwners.removeAll()
    }

    // MARK: - Subscription API

    /// Subscribe to a connector. Both callbacks are optional so apps can
    /// opt in to passive events, interactions, or both.
    /// Returns a ``Subscription`` token.
    @discardableResult
    func subscribe(
        connectorId: String,
        onEvent: ((AgentEvent) -> Void)? = nil,
        onInteraction: ((ConnectorInteraction) async -> Void)? = nil
    ) -> ConnectorSubscription {
        let handler = Handler(
            id: UUID(),
            onEvent: onEvent,
            onInteraction: onInteraction
        )
        handlers[connectorId, default: []].append(handler)
        return ConnectorSubscription(connectorId: connectorId, id: handler.id)
    }

    /// Detach a previously-installed subscriber.
    func unsubscribe(_ subscription: ConnectorSubscription) {
        handlers[subscription.connectorId]?.removeAll { $0.id == subscription.id }
    }

    /// Subscriber count for diagnostics / tests.
    func subscriberCount(connectorId: String) -> Int {
        handlers[connectorId]?.count ?? 0
    }
}
