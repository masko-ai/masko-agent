import Foundation

// MARK: - Tier 1: namespaces every app may use

/// Lifetime namespace for a keyed mascot requested behavior input.
///
/// The app id is added by ``AppRuntimeMascotControl``. A key/scope pair only
/// replaces requests from the same app.
enum MascotBehaviorScope: Equatable {
    case app
    case session(String)

    func dedupeKey(for key: String) -> String {
        switch self {
        case .app:
            return "app:\(key)"
        case let .session(sessionId):
            return "session:\(sessionId):\(key)"
        }
    }
}

/// Read-only identity and graph vocabulary for the mascot that has committed
/// to the persistent Desktop runtime.
struct MascotRuntimeSnapshot: Codable, Equatable {
    let id: String
    let mascotId: String?
    let name: String
    let origin: String
    let listingId: String?
    let slug: String?
    let graphVersion: String
    let initialNode: String
    let inputNames: [String]
    let behaviors: [String]
    let actions: [String]
}

/// Public mascot expression API.
///
/// Channels:
/// - ``place(_:animated:)`` — semantic placement request
/// - ``behavior(_:priority:mode:loopExitMode:lifetime:payload:ttl:dedupeKey:)`` — portable behavior target
/// - ``behavior(_:priority:mode:ttl:key:scope:)`` — keyed requested behavior input
/// - ``action(_:priority:routing:mode:lifetime:ttl:dedupeKey:)`` — mascot-specific named input; same request and arbitration as behavior, only the canvas addressing differs
/// - ``transaction(_:)`` - atomically apply related mascot input clears and requests
/// - ``supportsInput(_:)`` — read-only query against the active mascot graph
@MainActor
struct MascotContext {
    /// The successfully committed persistent mascot, or nil before the first
    /// persistent runtime commit.
    let current: () -> MascotRuntimeSnapshot?

    /// Request a high-level placement preference without choosing exact
    /// coordinates. The placement channel resolves the preference before
    /// the overlay runtime moves the panel.
    let place: (_ preference: MascotPlacementPreference, _ animated: Bool) -> String?

    private let behaviorWithPayloadAndRoutingPolicy: (
        _ family: MascotBehaviorFamily,
        _ priority: Double,
        _ mode: MascotInputMode,
        _ routingPolicy: MascotRoutingPolicy,
        _ inputLifetime: MascotInputLifetime,
        _ payload: MascotBehaviorPayload?,
        _ ttl: TimeInterval?,
        _ dedupeKey: String?
    ) -> String?

    /// Request a mascot-specific named input. Same request struct, same
    /// arbitration, same TTL/dedupe semantics as behavior requests — the
    /// target (a named `action::` input vs a portable family) is the only
    /// difference.
    private let actionRequest: (
        _ name: String,
        _ priority: Double,
        _ routingPolicy: MascotRoutingPolicy,
        _ inputLifetime: MascotInputLifetime,
        _ mode: MascotInputMode,
        _ ttl: TimeInterval?,
        _ dedupeKey: String?
    ) -> String?

    let speech: (
        _ text: String,
        _ priority: Double,
        _ mode: MascotInputMode,
        _ ttl: TimeInterval?,
        _ typing: Bool,
        _ linkedBehavior: MascotBehaviorFamily?,
        _ dedupeKey: String?
    ) -> String

    /// Clear a previously submitted requested input.
    let clear: (_ inputId: String) -> Void
    let clearSpeech: (_ speechId: String) -> Void

    private let transactMascotInputs: (_ build: (inout MascotInputTransaction) -> Void) -> Void
    private let clearBehaviorByKey: (_ key: String, _ scope: MascotBehaviorScope) -> Void
    private let clearSpeechByKey: (_ key: String, _ scope: MascotBehaviorScope) -> Void
    let supportsInput: (_ name: String) -> Bool

    init(
        current: @escaping () -> MascotRuntimeSnapshot? = { nil },
        place: @escaping (_ preference: MascotPlacementPreference, _ animated: Bool) -> String? = { _, _ in UUID().uuidString },
        behavior: @escaping (
            _ family: MascotBehaviorFamily,
            _ priority: Double,
            _ mode: MascotInputMode,
            _ routingPolicy: MascotRoutingPolicy,
            _ inputLifetime: MascotInputLifetime,
            _ payload: MascotBehaviorPayload?,
            _ ttl: TimeInterval?,
            _ dedupeKey: String?
        ) -> String? = { _, _, _, _, _, _, _, _ in UUID().uuidString },
        action: @escaping (
            _ name: String,
            _ priority: Double,
            _ routingPolicy: MascotRoutingPolicy,
            _ inputLifetime: MascotInputLifetime,
            _ mode: MascotInputMode,
            _ ttl: TimeInterval?,
            _ dedupeKey: String?
        ) -> String? = { _, _, _, _, _, _, _ in UUID().uuidString },
        speech: @escaping (
            _ text: String,
            _ priority: Double,
            _ mode: MascotInputMode,
            _ ttl: TimeInterval?,
            _ typing: Bool,
            _ linkedBehavior: MascotBehaviorFamily?,
            _ dedupeKey: String?
        ) -> String = { _, _, _, _, _, _, _ in UUID().uuidString },
        clear: @escaping (_ inputId: String) -> Void = { _ in },
        clearSpeech: @escaping (_ speechId: String) -> Void = { _ in },
        transaction: @escaping (_ build: (inout MascotInputTransaction) -> Void) -> Void = { _ in },
        clearBehaviorByKey: @escaping (_ key: String, _ scope: MascotBehaviorScope) -> Void = { _, _ in },
        clearSpeechByKey: @escaping (_ key: String, _ scope: MascotBehaviorScope) -> Void = { _, _ in },
        supportsInput: @escaping (_ name: String) -> Bool = { _ in false }
    ) {
        self.current = current
        self.place = place
        self.behaviorWithPayloadAndRoutingPolicy = behavior
        self.actionRequest = action
        self.speech = speech
        self.clear = clear
        self.clearSpeech = clearSpeech
        self.transactMascotInputs = transaction
        self.clearBehaviorByKey = clearBehaviorByKey
        self.clearSpeechByKey = clearSpeechByKey
        self.supportsInput = supportsInput
    }

    func supportsBehavior(_ family: MascotBehaviorFamily) -> Bool {
        supportsInput(family.inputName)
    }

    func supportsAction(_ name: String) -> Bool {
        supportsInput(MascotCanvasInput.Action.inputName(for: name))
    }

    /// Request or replace a named behavior input owned by this app.
    @discardableResult
    func behavior(
        _ family: MascotBehaviorFamily,
        priority: Double,
        mode: MascotInputMode,
        loopExitMode: MascotBehaviorLoopExitMode = .afterLoop,
        lifetime: MascotInputLifetime = .held,
        payload: MascotBehaviorPayload? = nil,
        ttl: TimeInterval? = nil,
        dedupeKey: String?
    ) -> String? {
        behavior(
            family,
            priority: priority,
            mode: mode,
            routingPolicy: MascotRoutingPolicy(loopExitMode: loopExitMode),
            lifetime: lifetime,
            payload: payload,
            ttl: ttl,
            dedupeKey: dedupeKey
        )
    }

    /// Request or replace a named behavior input owned by this app.
    @discardableResult
    func behavior(
        _ family: MascotBehaviorFamily,
        priority: Double,
        mode: MascotInputMode,
        routingPolicy: MascotRoutingPolicy,
        lifetime: MascotInputLifetime = .held,
        payload: MascotBehaviorPayload? = nil,
        ttl: TimeInterval? = nil,
        dedupeKey: String?
    ) -> String? {
        behaviorWithPayloadAndRoutingPolicy(
            family,
            priority,
            mode,
            routingPolicy,
            lifetime,
            payload,
            ttl,
            dedupeKey
        )
    }

    /// Request a mascot-specific named input (`action::{name}`).
    ///
    /// The exact twin of ``behavior(_:priority:mode:routingPolicy:lifetime:payload:ttl:dedupeKey:)``
    /// with a named target instead of a family: same lifetime, arbitration,
    /// priority, TTL, dedupe, and routing semantics.
    @discardableResult
    func action(
        _ name: String,
        priority: Double,
        routing: MascotRoutingPolicy = .settledPath,
        mode: MascotInputMode = .background,
        lifetime: MascotInputLifetime = .held,
        ttl: TimeInterval? = nil,
        dedupeKey: String? = nil
    ) -> String? {
        actionRequest(name, priority, routing, lifetime, mode, ttl, dedupeKey)
    }

    /// Request or replace a named action owned by this app.
    @discardableResult
    func action(
        _ name: String,
        priority: Double,
        routing: MascotRoutingPolicy = .settledPath,
        mode: MascotInputMode = .background,
        lifetime: MascotInputLifetime = .held,
        ttl: TimeInterval? = nil,
        key: String,
        scope: MascotBehaviorScope = .app
    ) -> String? {
        actionRequest(
            name,
            priority,
            routing,
            lifetime,
            mode,
            ttl,
            scope.dedupeKey(for: key)
        )
    }

    /// Request or replace a named behavior input owned by this app.
    ///
    /// Use this for ongoing app/session state such as "activity". The same
    /// key and scope replace the previous request, so app code does not manage
    /// generated input ids.
    @discardableResult
    func behavior(
        _ family: MascotBehaviorFamily,
        priority: Double,
        mode: MascotInputMode,
        loopExitMode: MascotBehaviorLoopExitMode = .afterLoop,
        lifetime: MascotInputLifetime = .held,
        payload: MascotBehaviorPayload? = nil,
        ttl: TimeInterval? = nil,
        key: String,
        scope: MascotBehaviorScope = .app
    ) -> String? {
        behavior(
            family,
            priority: priority,
            mode: mode,
            routingPolicy: MascotRoutingPolicy(loopExitMode: loopExitMode),
            lifetime: lifetime,
            payload: payload,
            ttl: ttl,
            key: key,
            scope: scope
        )
    }

    /// Request or replace a named behavior input owned by this app.
    ///
    /// Use this overload for requests that need graph-entry semantics beyond
    /// default loop-boundary timing.
    @discardableResult
    func behavior(
        _ family: MascotBehaviorFamily,
        priority: Double,
        mode: MascotInputMode,
        routingPolicy: MascotRoutingPolicy,
        lifetime: MascotInputLifetime = .held,
        payload: MascotBehaviorPayload? = nil,
        ttl: TimeInterval? = nil,
        key: String,
        scope: MascotBehaviorScope = .app
    ) -> String? {
        behaviorWithPayloadAndRoutingPolicy(
            family,
            priority,
            mode,
            routingPolicy,
            lifetime,
            payload,
            ttl,
            scope.dedupeKey(for: key)
        )
    }

    /// Clear a named behavior input owned by this app.
    func clearBehavior(key: String, scope: MascotBehaviorScope = .app) {
        clearBehaviorByKey(key, scope)
    }

    /// Apply related mascot input clears and behavior requests as one resolved
    /// frame. Use keyed behavior/action replacement for single-slot state changes.
    func transaction(_ build: (inout MascotInputTransaction) -> Void) {
        transactMascotInputs(build)
    }

    @discardableResult
    func say(
        _ text: String,
        priority: Double,
        mode: MascotInputMode = .interrupt,
        ttl: TimeInterval? = 6,
        typing: Bool = true,
        linkedBehavior: MascotBehaviorFamily? = nil,
        key: String,
        scope: MascotBehaviorScope = .app
    ) -> String {
        speech(text, priority, mode, ttl, typing, linkedBehavior, scope.dedupeKey(for: key))
    }

    func clearSpeech(key: String, scope: MascotBehaviorScope = .app) {
        clearSpeechByKey(key, scope)
    }
}

/// Submit user interactions into the Control router.
///
/// Apps own the business meaning of the response by attaching an
/// ``InteractionResponseHandling`` implementation to the interaction. Control
/// owns display, dedupe, lifecycle, and routing back to that handler.
@MainActor
struct InteractionsContext {
    /// Present an active interaction and suspend until the user resolves it.
    let request: (_ interaction: InteractionSubmission) async -> Void

    static let noop = InteractionsContext(request: { _ in })
}

@MainActor
struct HapticsContext {
    let _play: (_ style: HapticFeedbackStyle, _ key: String?) -> Bool

    static let noop = HapticsContext(_play: { _, _ in false })

    @discardableResult
    func play(_ style: HapticFeedbackStyle, key: String? = nil) -> Bool {
        _play(style, key)
    }
}

// MARK: - Tier 2: AgentContext — only for agent integrations

/// Agent-specific runtime APIs. Apps that don't integrate an agent receive
/// a no-op implementation.
///
/// Sub-namespaces:
/// - ``AgentSessionsContext`` — record normalized session facts
/// - ``AgentTokensContext`` — record token usage
/// - ``AgentPermissionsContext`` — permission card lifecycle
/// - ``AgentLifecycleContext`` — agent lifecycle output arbitration
@MainActor
struct AgentContext {
    let sessions: AgentSessionsContext
    let tokens: AgentTokensContext
    let permissions: AgentPermissionsContext
    let lifecycle: AgentLifecycleContext

    static let noop: AgentContext = AgentContext(
        sessions: .noop,
        tokens: .noop,
        permissions: .noop,
        lifecycle: .noop
    )
}

@MainActor
struct AgentSessionsContext {
    /// Record a normalized session fact in shared session memory.
    let record: (_ event: AgentSessionEvent) -> Void

    /// Current active sessions owned by this Agent App.
    let currentActivity: () -> [AgentSessionActivity]

    /// Observe authoritative changes for this Agent App only.
    let observeActivity: (
        _ observer: @escaping ([AgentSessionActivity]) -> Void
    ) -> AgentSessionActivitySubscription

    let stopObservingActivity: (_ subscription: AgentSessionActivitySubscription) -> Void

    init(
        record: @escaping (_ event: AgentSessionEvent) -> Void,
        currentActivity: @escaping () -> [AgentSessionActivity] = { [] },
        observeActivity: @escaping (
            _ observer: @escaping ([AgentSessionActivity]) -> Void
        ) -> AgentSessionActivitySubscription = { _ in .placeholder() },
        stopObservingActivity: @escaping (
            _ subscription: AgentSessionActivitySubscription
        ) -> Void = { _ in }
    ) {
        self.record = record
        self.currentActivity = currentActivity
        self.observeActivity = observeActivity
        self.stopObservingActivity = stopObservingActivity
    }

    static let noop = AgentSessionsContext(record: { _ in })
}

@MainActor
struct AgentLifecycleContext {
    /// Apply Control arbitration to one agent lifecycle input and deliver the
    /// result: the task-complete toast and the mascot reaction.
    let handle: (_ input: AgentLifecycleInput) -> Void

    static let noop = AgentLifecycleContext { _ in }
}

@MainActor
struct AgentTokensContext {
    /// Record token usage from an event.
    let record: (_ event: AgentEvent) -> Void

    static let noop = AgentTokensContext(record: { _ in })
}

@MainActor
struct AgentPermissionsContext {
    /// Cache a PreToolUse tool-use ID before its matching PermissionRequest.
    /// `command` distinguishes concurrent same-tool calls so a burst of shell
    /// commands does not collide on one cache key.
    let cache: (
        _ sessionId: String,
        _ agentId: String?,
        _ toolName: String,
        _ toolUseId: String,
        _ command: String?
    ) -> Void

    /// Dismiss the specific permission card associated with a tool-use ID.
    let dismissByToolUseId: (_ sessionId: String, _ toolUseId: String) -> Void

    /// Dismiss all active permission cards for a given agent.
    let dismissForAgent: (_ sessionId: String, _ agentId: String?) -> Void

    /// True when the session has at least one unresolved permission request.
    let hasActivePermissionRequest: (_ sessionId: String) -> Bool

    /// Dismiss session toasts when the user resumes typing.
    let dismissToastsForSession: (_ sessionId: String) -> Void

    /// Resolve active permission rows whose response transport disappeared.
    let cleanupStale: () -> Void

    init(
        cache: @escaping (
            _ sessionId: String,
            _ agentId: String?,
            _ toolName: String,
            _ toolUseId: String,
            _ command: String?
        ) -> Void,
        dismissByToolUseId: @escaping (_ sessionId: String, _ toolUseId: String) -> Void,
        dismissForAgent: @escaping (_ sessionId: String, _ agentId: String?) -> Void,
        hasActivePermissionRequest: @escaping (_ sessionId: String) -> Bool,
        dismissToastsForSession: @escaping (_ sessionId: String) -> Void,
        cleanupStale: @escaping () -> Void = {}
    ) {
        self.cache = cache
        self.dismissByToolUseId = dismissByToolUseId
        self.dismissForAgent = dismissForAgent
        self.hasActivePermissionRequest = hasActivePermissionRequest
        self.dismissToastsForSession = dismissToastsForSession
        self.cleanupStale = cleanupStale
    }

    static let noop = AgentPermissionsContext(
        cache: { _, _, _, _, _ in },
        dismissByToolUseId: { _, _ in },
        dismissForAgent: { _, _ in },
        hasActivePermissionRequest: { _ in false },
        dismissToastsForSession: { _ in },
        cleanupStale: {}
    )
}

// MARK: - AppRuntimeContext

/// The runtime interface passed to a ``MaskoSystemApp`` on start.
///
/// The tier-1 surface (`mascot`, `interactions`, `haptics`) is what every app
/// uses. The tier-2 surface (`agent.*`) is only for agent integrations.
///
/// Overlay coordination stays inside Control channels and app-runtime effects.
@MainActor
struct AppRuntimeContext {
    init(
        mascot: MascotContext,
        interactions: InteractionsContext,
        haptics: HapticsContext,
        agent: AgentContext
    ) {
        self.mascot = mascot
        self.interactions = interactions
        self.haptics = haptics
        self.agent = agent
    }

    // Tier 1 — every app

    /// Mascot expression, placement, behavior, and action requests.
    let mascot: MascotContext

    /// User interactions submitted to the Control router.
    let interactions: InteractionsContext

    /// Physical feedback requests. Control owns settings, cooldown, and delivery.
    let haptics: HapticsContext

    // Tier 2 — agent integrations only

    /// Agent-specific APIs (sessions, tokens, permissions, lifecycle).
    let agent: AgentContext
}
