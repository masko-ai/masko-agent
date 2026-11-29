import Foundation

// Top-level subscription tokens. They live here (not nested inside EventBus
// or ConnectorRegistry) so app-facing APIs can return them without the word
// "Bus" or "Registry" appearing in the developer surface.
//
// Apps never see these types: they declare ``MaskoSystemApp/subscriptions``
// and the runtime keeps the tokens and detaches them on `stop()`.

// MARK: - MascotInputSubscription

/// Token returned when an app subscribes to mascot inputs with manual
/// lifetime control.
struct MascotInputSubscription: Hashable, Sendable {
    /// Stable identity used to identify this subscription for unsubscription.
    let id: UUID
    /// Filter stage; `nil` means "every stage".
    let stage: MascotInputStage?
    /// Filter name; `nil` means "every input name".
    let name: String?

    init(id: UUID = UUID(), stage: MascotInputStage? = nil, name: String?) {
        self.id = id
        self.stage = stage
        self.name = name
    }

    /// Placeholder token for tests/no-op contexts. Passing it to
    /// `unsubscribe(_:)` is safely a no-op.
    static func placeholder(stage: MascotInputStage? = nil, name: String? = nil) -> MascotInputSubscription {
        MascotInputSubscription(stage: stage, name: name)
    }
}
// MARK: - ConnectorSubscription

/// Token returned when an app subscribes to a connector with manual lifetime
/// control.
struct ConnectorSubscription: Hashable, Sendable {
    /// The connector id this subscription is attached to.
    let connectorId: String
    /// Stable identity used to identify this subscription for unsubscription.
    let id: UUID

    init(connectorId: String, id: UUID = UUID()) {
        self.connectorId = connectorId
        self.id = id
    }

    /// Placeholder token for tests/no-op contexts.
    static func placeholder(connectorId: String) -> ConnectorSubscription {
        ConnectorSubscription(connectorId: connectorId)
    }
}
