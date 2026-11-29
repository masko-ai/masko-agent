import Foundation

// MARK: - MaskoSystemApp

/// Protocol for the native system apps shipped inside Masko for Mac. Every app
/// is one of these.
///
/// A `MaskoSystemApp` handles app-specific business logic for connector
/// outputs via an ``AppRuntimeContext``. Connectors own transport lifecycle;
/// apps interpret outputs and request notifications, interactions, mascot
/// behavior, and other Control actions.
///
/// ## Design rationale
///
/// - **Conforming types must be reference types** (`AnyObject`) so they can hold
///   transport/connection state between ``start(context:)`` and ``stop()``
///   calls without copying that state on every method call.
///
/// - **`AppRuntimeContext` is a struct** (see `AppRuntimeContext.swift`), not a
///   protocol, so the app layer remains a thin value boundary. Wiring happens
///   once in the runtime manager; the app only sees the operations it needs.
///
/// - **`@MainActor` isolation** matches ``EventBus``, connector callbacks, and all
///   current store types, so bridging to the existing kernel requires no actor
///   hops.
@MainActor
protocol MaskoSystemApp: AnyObject {
    /// Stable, lowercase, dot-namespaced identifier.
    ///
    /// Examples: `"claude-code"`, `"codex"`, `"cursor"`.
    /// Used as the key for app preferences and storage and as the default
    /// source filter for incoming events.
    var id: String { get }

    /// Declarative subscriptions the runtime wires up on `start` and detaches
    /// on `stop`, so apps never hold subscription tokens themselves.
    var subscriptions: [MaskoAppSubscription] { get }

    /// Called after a new mascot or a new canvas commits. Held mascot-specific
    /// actions are dropped at that boundary, so apps that hold a pose request
    /// it again here. Default: no-op.
    func onMascotChanged(_ mascot: MascotRuntimeSnapshot)

    /// Returns `true` if the app is available on this machine.
    ///
    /// Override to gate on binary presence, config file existence, or any
    /// other environment check. The default returns `true` (always available).
    func isAvailable() -> Bool

    /// Start the app and wire app-local business logic to `context`.
    ///
    /// Implementations receive connector outputs through ``subscriptions``
    /// and submit requests through the typed capability
    /// surfaces on ``AppRuntimeContext``.
    ///
    /// - Parameter context: The runtime context that routes events into the
    ///   Masko event kernel. Valid only for the lifetime of this start/stop
    ///   cycle; do not hold it beyond ``stop()``.
    /// - Throws: Any setup error (e.g. missing binary, port conflict).
    func start(context: AppRuntimeContext) throws

    /// Tear down app-local state owned by this app.
    ///
    /// After this returns the app must not call anything on the
    /// ``AppRuntimeContext`` it received in ``start(context:)``.
    func stop()

    // Declarative subscription handlers. These MUST be declared in the
    // protocol itself (not just in an extension) so the runtime's calls
    // dispatch dynamically to the concrete app's implementation. Methods
    // declared only in a protocol extension use static dispatch through
    // the existential and would always hit the no-op defaults.

    /// Called for every input declared in ``subscriptions`` of kind
    /// `.input` whenever its value changes. Default: no-op.
    func onInput(_ name: String, value: ConditionValue, context: AppRuntimeContext)

    /// Called for every event arriving from a connector declared in
    /// ``subscriptions`` of kind `.connectorEvent`. Default: no-op.
    func onConnectorEvent(_ event: AgentEvent, from connectorId: String, context: AppRuntimeContext)

    /// Called for every interaction (permission prompt) arriving from a
    /// connector declared in ``subscriptions`` of kind
    /// `.connectorInteraction`. Default: no-op.
    func onConnectorInteraction(_ interaction: ConnectorInteraction, from connectorId: String, context: AppRuntimeContext) async
}

/// Marker for first-party integrations that need the privileged agent runtime
/// context for session, token, and permission lifecycle updates.
///
/// Agent access is a privileged runtime tier. Keeping it explicit in the type
/// system lets the runtime decide which apps get the agent context.
protocol MaskoAgentSystemApp: MaskoSystemApp {}

// MARK: - Default Implementation

extension MaskoSystemApp {
    func isAvailable() -> Bool { true }

    func onMascotChanged(_ mascot: MascotRuntimeSnapshot) {}

    // Default no-op implementations. Apps override only the handlers they
    // need based on their subscriptions.
    func onInput(_ name: String, value: ConditionValue, context: AppRuntimeContext) {}
    func onConnectorEvent(_ event: AgentEvent, from connectorId: String, context: AppRuntimeContext) {}
    func onConnectorInteraction(_ interaction: ConnectorInteraction, from connectorId: String, context: AppRuntimeContext) async {}
}
