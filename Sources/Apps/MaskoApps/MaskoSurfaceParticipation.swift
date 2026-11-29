import AppKit
import Foundation

/// Correlates a rendered host projection with the public surface lifecycle
/// that created it. Renderers may use different internal participant ids, but
/// observability and cleanup retain this stable app-facing identity.
struct MaskoSurfaceLifecycleIdentity: Equatable, Sendable {
    let identity: MaskoSurfaceIdentity
    let presentationId: String

    var appId: String { identity.appId }
    var surfaceId: String { identity.surfaceId }
    var instanceId: String? { identity.instanceId }

    init(
        appId: String,
        surfaceId: String,
        instanceId: String? = nil,
        presentationId: String
    ) {
        self.identity = MaskoSurfaceIdentity(
            appId: appId,
            surfaceId: surfaceId,
            instanceId: instanceId
        )
        self.presentationId = presentationId
    }

    init(identity: MaskoSurfaceIdentity, presentationId: String) {
        self.identity = identity
        self.presentationId = presentationId
    }
}

/// Attention competition between overlapping surfaces. It mirrors the mascot
/// request modes but stays its own type, because it ranks screen regions.
enum MaskoAppSurfaceAttentionMode: String, Codable, Hashable, Sendable, CaseIterable {
    case background
    case exclusive
    case interrupt

    /// Ranking used by the arbiter; higher wins a contested zone.
    var rank: Int {
        switch self {
        case .background: return 0
        case .exclusive: return 1
        case .interrupt: return 2
        }
    }
}

/// Keyboard focus a surface may take.
enum MaskoSurfaceKeyboardPolicy: String, Codable, Hashable, Sendable, CaseIterable {
    case passive
    case focusable
    case modal
}

/// Attention requested by content mounted in a surface. This is the same
/// mode/priority vocabulary app surface declarations resolve into; it contains
/// no renderer, panel, keyboard, focus, or feature-specific state.
struct MaskoSurfaceAttention: Equatable {
    let mode: MaskoAppSurfaceAttentionMode
    let priority: Double
}

/// Whether host-level shortcuts may target a surface. This is separate from
/// the archetype's keyboard focus policy and from actual AppKit/WebKit focus.
enum MaskoSurfaceShortcutScope: Equatable, Sendable {
    case none
    case focused
    case visible
    case modal

    var precedenceRank: Int {
        switch self {
        case .none: return 0
        case .focused: return 1
        case .visible: return 2
        case .modal: return 3
        }
    }
}

/// Stable declaration owned by the surface feature. Identity, archetype, focus
/// policy, and shortcut eligibility travel together instead of being rebuilt by
/// AppStore or a generic input service.
struct MaskoSurfaceDefinition: Equatable, Sendable {
    let id: String
    let archetype: MaskoSurfaceArchetype
    let shortcutScope: MaskoSurfaceShortcutScope
    let shortcuts: MaskoSurfaceShortcutPolicy
    let keyboardPolicy: MaskoSurfaceKeyboardPolicy
    let cardinality: MaskoSurfaceCardinality

    init(
        id: String,
        archetype: MaskoSurfaceArchetype,
        keyboardPolicy: MaskoSurfaceKeyboardPolicy = .passive,
        cardinality: MaskoSurfaceCardinality = .one,
        shortcutScope: MaskoSurfaceShortcutScope = .none,
        shortcuts: MaskoSurfaceShortcutPolicy = []
    ) {
        precondition(!id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "A surface definition requires an identity")
        precondition(shortcutScope != .none || shortcuts.isEmpty, "A surface with shortcuts requires a routing scope")
        precondition(shortcutScope == .none || !shortcuts.isEmpty, "A shortcut routing scope requires shortcuts")
        self.id = id
        self.archetype = archetype
        self.keyboardPolicy = keyboardPolicy
        self.cardinality = cardinality
        self.shortcutScope = shortcutScope
        self.shortcuts = shortcuts
    }

    func participation(attention: MaskoSurfaceAttention) -> MaskoSurfaceParticipation {
        MaskoSurfaceParticipation(
            definition: self,
            attention: attention
        )
    }
}

/// A rendered surface's declaration before its host supplies current geometry.
/// Surface owners declare this value. Hosts attach a frame, and the shared
/// arbiter receives only ``MaskoSurfaceParticipant`` values.
struct MaskoSurfaceParticipation: Equatable {
    let id: String
    let archetype: MaskoSurfaceArchetype
    let attention: MaskoSurfaceAttention
    let cardinality: MaskoSurfaceCardinality
    let lifecycleIdentity: MaskoSurfaceLifecycleIdentity?

    init(
        definition: MaskoSurfaceDefinition,
        attention: MaskoSurfaceAttention,
        lifecycleIdentity: MaskoSurfaceLifecycleIdentity? = nil
    ) {
        precondition(attention.priority.isFinite, "A surface priority must be finite")
        precondition((0...100).contains(attention.priority), "A surface priority must be between 0 and 100")
        self.id = definition.id
        self.archetype = definition.archetype
        self.attention = attention
        self.cardinality = definition.cardinality
        self.lifecycleIdentity = lifecycleIdentity
    }

    func participant(frame: NSRect) -> MaskoSurfaceParticipant {
        MaskoSurfaceParticipant(
            id: id,
            frame: frame,
            priority: attention.priority,
            archetype: archetype,
            mode: attention.mode,
            multiplicityKey: id,
            cardinality: cardinality,
            lifecycleIdentity: lifecycleIdentity
        )
    }
}
