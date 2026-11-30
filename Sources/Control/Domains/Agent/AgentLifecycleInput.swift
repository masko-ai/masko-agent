import Foundation

struct AgentLifecycleInput: Equatable {
    enum Kind: Equatable {
        /// A new turn began (the person sent a prompt).
        case started
        case completed
        case interrupted
        case failed
        case other
    }

    let kind: Kind
    let sessionId: String
    let source: String
    let projectName: String?
    /// The conversation's title, when the agent has one.
    let title: String?
    let hasActivePermissionRequest: Bool
    /// Which Claude account produced this event; nil with a single account.
    let accountBadge: ClaudeAccountRegistry.Badge?

    init(
        kind: Kind,
        sessionId: String,
        source: String,
        projectName: String? = nil,
        title: String? = nil,
        hasActivePermissionRequest: Bool = false,
        accountBadge: ClaudeAccountRegistry.Badge? = nil
    ) {
        self.kind = kind
        self.sessionId = sessionId
        self.source = source
        self.projectName = projectName
        self.title = title
        self.hasActivePermissionRequest = hasActivePermissionRequest
        self.accountBadge = accountBadge
    }
}

struct AgentLifecycleToast: Equatable {
    let sourceId: String
    let title: String
    let body: String?
    let category: NotificationCategory
    let sessionId: String?
    let duration: TimeInterval
    var accountBadge: ClaudeAccountRegistry.Badge? = nil
}

enum AgentLifecycleResolver {
    static func resolve(_ input: AgentLifecycleInput) -> ControlDecision {
        ControlDecision(
            notificationToast: resolveToast(input),
            mascotRequestedInputs: resolveMascotRequestedInputs(input)
        )
    }

    private static func resolveToast(_ input: AgentLifecycleInput) -> AgentLifecycleToast? {
        guard input.kind == .completed,
              !input.hasActivePermissionRequest else {
            return nil
        }

        return AgentLifecycleToast(
            sourceId: input.source,
            title: toastTitle(for: input),
            body: "Task completed",
            category: .taskCompleted,
            sessionId: input.sessionId,
            duration: 8,
            accountBadge: input.accountBadge
        )
    }

    private static func toastTitle(for input: AgentLifecycleInput) -> String {
        // Hermes's project is often a server's home folder, so never its
        // name: the conversation's title, else "Hermes".
        if AgentSource(rawSource: input.source) == .hermes {
            return input.title ?? "Hermes"
        }
        return input.title ?? input.projectName ?? fallbackTitle(for: input.source)
    }

    private static func fallbackTitle(for source: String) -> String {
        AgentConnectionTarget(source: AgentSource(rawSource: source))?.displayName ?? "Project"
    }

    private static func resolveMascotRequestedInputs(_ input: AgentLifecycleInput) -> [MascotRequestedInput] {
        guard !input.hasActivePermissionRequest else { return [] }

        switch input.kind {
        case .completed:
            return [lifecycleBehaviorInput(
                input: input,
                family: .celebrate,
                mode: .interrupt,
                priority: 90,
                ttl: 4,
                routingPolicy: MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop),
                inputLifetime: .pulse
            )]
        case .failed:
            return [lifecycleBehaviorInput(
                input: input,
                family: .error,
                mode: .interrupt,
                priority: 94,
                ttl: 8,
                routingPolicy: MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop)
            )]
        case .started, .interrupted, .other:
            return []
        }
    }

    private static func lifecycleBehaviorInput(
        input: AgentLifecycleInput,
        family: MascotBehaviorFamily,
        mode: MascotInputMode,
        priority: Double,
        ttl: TimeInterval,
        routingPolicy: MascotRoutingPolicy = .settledPath,
        inputLifetime: MascotInputLifetime = .held
    ) -> MascotRequestedInput {
        MascotRequestedInput(
            id: lifecycleBehaviorId(input: input, family: family),
            source: input.source,
            target: .behavior(family),
            mode: mode,
            routingPolicy: routingPolicy,
            priority: priority,
            expiresAt: Date().addingTimeInterval(ttl),
            dedupeKey: lifecycleBehaviorId(input: input, family: family),
            inputLifetime: inputLifetime
        )
    }

    private static func lifecycleBehaviorId(
        input: AgentLifecycleInput,
        family: MascotBehaviorFamily
    ) -> String {
        "agent-lifecycle:\(input.sessionId):\(family.rawValue)"
    }
}
