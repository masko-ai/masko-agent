import Foundation

// MARK: - Declarative subscriptions

/// One declarative subscription an app wants the runtime to wire up.
///
/// Apps list these in ``MaskoSystemApp/subscriptions``. The runtime reads them on `start`,
/// installs the corresponding subscription, and detaches it on `stop`.
/// Apps don't store subscription tokens themselves.
struct MaskoAppSubscription: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        /// Mascot input (physics/environment/system/activity/custom).
        case input
        /// Agent event from a connector (`AgentEvent` stream).
        case connectorEvent
        /// Active interaction (permission prompt) from a connector.
        case connectorInteraction
    }

    let kind: Kind
    /// Input name (for `.input`) or connector id (for connector kinds).
    let target: String

    // Convenience factories for cleaner subscription lists.

    /// Subscribe to a mascot input.
    static func input(_ name: String) -> MaskoAppSubscription {
        MaskoAppSubscription(kind: .input, target: name)
    }

    /// Subscribe to events from a connector.
    static func connector(_ id: String) -> MaskoAppSubscription {
        MaskoAppSubscription(kind: .connectorEvent, target: id)
    }

    /// Subscribe to interactions (permission prompts) from a connector.
    static func interaction(_ connectorId: String) -> MaskoAppSubscription {
        MaskoAppSubscription(kind: .connectorInteraction, target: connectorId)
    }
}
