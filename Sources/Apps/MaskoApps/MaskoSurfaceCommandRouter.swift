import Foundation

struct MaskoSurfaceCommandRegistration {
    typealias Handler = (MaskoSurfaceCommand) -> Bool
    let definition: MaskoSurfaceDefinition
    let handler: Handler
}

@MainActor
final class MaskoSurfaceCommandRegistry {
    // Performance: arbitration changes sort only the currently mounted surface
    // set, with no timers, background work, filesystem I/O, or network I/O.
    typealias Handler = (MaskoSurfaceCommand) -> Bool
    private struct Registration {
        let definition: MaskoSurfaceDefinition
        let handler: Handler
    }
    private var registrationsBySurfaceID: [String: Registration] = [:]

    func register(
        _ definition: MaskoSurfaceDefinition,
        handler: @escaping Handler
    ) {
        precondition(definition.shortcutScope != .none, "A command route requires a shortcut scope")
        precondition(registrationsBySurfaceID[definition.id] == nil, "A surface command route may only be registered once")
        registrationsBySurfaceID[definition.id] = Registration(
            definition: definition,
            handler: handler
        )
    }

    func register(_ registration: MaskoSurfaceCommandRegistration) {
        register(registration.definition, handler: registration.handler)
    }

    func register(_ registrations: [MaskoSurfaceCommandRegistration]) {
        registrations.forEach(register)
    }

    func route(for decisions: [MaskoSurfaceParticipantDecision]) -> MaskoSurfaceCommandRoute? {
        decisions.lazy
            .filter(\.isVisible)
            .filter {
                guard let registration = self.registrationsBySurfaceID[$0.participant.id] else { return false }
                return registration.definition.shortcutScope == .modal
                    || registration.definition.shortcutScope == .visible
            }
            .sorted { lhs, rhs in
                guard let lhsRegistration = self.registrationsBySurfaceID[lhs.participant.id],
                      let rhsRegistration = self.registrationsBySurfaceID[rhs.participant.id] else {
                    return MaskoSurfaceArbiter.ranksAhead(lhs.participant, rhs.participant)
                }
                let lhsRank = lhsRegistration.definition.shortcutScope.precedenceRank
                let rhsRank = rhsRegistration.definition.shortcutScope.precedenceRank
                if lhsRank != rhsRank { return lhsRank > rhsRank }
                return MaskoSurfaceArbiter.ranksAhead(lhs.participant, rhs.participant)
            }
            .first
            .flatMap { decision in
                guard let registration = registrationsBySurfaceID[decision.participant.id] else { return nil }
                return MaskoSurfaceCommandRoute(
                    surfaceID: decision.participant.id,
                    keyboardPolicy: registration.definition.keyboardPolicy,
                    shortcutScope: registration.definition.shortcutScope,
                    shortcutPolicy: registration.definition.shortcuts,
                    attentionMode: decision.participant.mode,
                    priority: decision.participant.priority,
                    updatedAt: decision.participant.updatedAt,
                    sequence: decision.participant.sequence
                )
            }
    }

    func route(_ command: MaskoSurfaceCommand, to surfaceID: String) -> Bool {
        registrationsBySurfaceID[surfaceID]?.handler(command) ?? false
    }

}

struct MaskoSurfaceCommandRoute: Equatable, Sendable {
    let surfaceID: String
    let keyboardPolicy: MaskoSurfaceKeyboardPolicy
    let shortcutScope: MaskoSurfaceShortcutScope
    let shortcutPolicy: MaskoSurfaceShortcutPolicy
    let attentionMode: MaskoAppSurfaceAttentionMode
    let priority: Double
    let updatedAt: Date
    let sequence: Int

    init(
        surfaceID: String,
        keyboardPolicy: MaskoSurfaceKeyboardPolicy,
        shortcutScope: MaskoSurfaceShortcutScope,
        shortcutPolicy: MaskoSurfaceShortcutPolicy,
        attentionMode: MaskoAppSurfaceAttentionMode = .background,
        priority: Double = 40,
        updatedAt: Date = .distantPast,
        sequence: Int = 0
    ) {
        self.surfaceID = surfaceID
        self.keyboardPolicy = keyboardPolicy
        self.shortcutScope = shortcutScope
        self.shortcutPolicy = shortcutPolicy
        self.attentionMode = attentionMode
        self.priority = priority
        self.updatedAt = updatedAt
        self.sequence = sequence
    }
}

/// The single timeline owner for keyboard command routing. Nested domain
/// handling participates in the active trace without emitting a second
/// received/routed/terminal sequence.
enum MaskoSurfaceCommandTimeline {
    @TaskLocal private static var isRecording = false

    static func perform(
        command: String,
        route: MaskoSurfaceCommandRoute?,
        operation: () -> Bool
    ) -> Bool {
        guard !isRecording else { return operation() }

        let received = emit(
            .commandReceived,
            command: command,
            route: route,
            outcome: nil
        )
        let context = MaskoTimelineContext(
            traceId: received.traceId,
            parentEventId: MaskoDeveloperTimeline.shared.records(.detail) ? received.eventId : nil,
            operationId: UUID().uuidString
        )
        return $isRecording.withValue(true) {
            MaskoTimelineScope.withValue(context) {
                guard let route else {
                    _ = operation()
                    emit(
                        .commandPassedThrough,
                        command: command,
                        route: nil,
                        outcome: .rejected
                    )
                    return false
                }
                emit(.commandRouted, command: command, route: route, outcome: nil)
                let handled = operation()
                emit(
                    handled ? .commandHandled : .commandUnhandled,
                    command: command,
                    route: route,
                    outcome: handled ? .success : .rejected
                )
                return handled
            }
        }
    }

    @discardableResult
    private static func emit(
        _ event: MaskoTimelineEventName,
        command: String,
        route: MaskoSurfaceCommandRoute?,
        outcome: MaskoTimelineOutcome?
    ) -> MaskoTimelineEmission {
        let details: [String: MaskoTimelineValue] = [
            "command": .string(command),
            "route_surface": route.map { .string($0.surfaceID) } ?? .null,
            "shortcut_scope": route.map { .string($0.shortcutScope.timelineName) } ?? .null
        ]
        return MaskoDeveloperTimeline.shared.emit(
            event,
            source: "surface-command-router",
            level: .detail,
            outcome: outcome,
            details: details
        )
    }
}

/// Selects the visible registered surface handler for a command. Concrete
/// command meaning lives in registered surface handlers.
@MainActor
final class MaskoSurfaceCommandRouter {
    private weak var hotkeyManager: GlobalHotkeyManager?
    private let registry: MaskoSurfaceCommandRegistry
    private var activeRoute: MaskoSurfaceCommandRoute?

    init(
        hotkeyManager: GlobalHotkeyManager,
        registry: MaskoSurfaceCommandRegistry
    ) {
        self.hotkeyManager = hotkeyManager
        self.registry = registry
    }

    func applySurfaceDecisions(_ decisions: [MaskoSurfaceParticipantDecision]) {
        activeRoute = registry.route(for: decisions)
        hotkeyManager?.setSurfaceCommandRoute(activeRoute)
    }

    @discardableResult
    func route(_ command: MaskoSurfaceCommand) -> Bool {
        MaskoSurfaceCommandTimeline.perform(
            command: command.timelineName,
            route: activeRoute
        ) { [self] in
            guard let activeRoute else { return false }
            return registry.route(command, to: activeRoute.surfaceID)
        }
    }

    @discardableResult
    func route(_ command: MaskoSurfaceCommand, toFocusedSurface surfaceID: String) -> Bool {
        let route = MaskoSurfaceCommandRoute(
            surfaceID: surfaceID,
            keyboardPolicy: .focusable,
            shortcutScope: .focused,
            shortcutPolicy: [],
            attentionMode: .background
        )
        return MaskoSurfaceCommandTimeline.perform(
            command: command.timelineName,
            route: route
        ) { [registry] in
            registry.route(command, to: surfaceID)
        }
    }
}

private extension MaskoSurfaceCommand {
    var timelineName: String {
        switch self {
        case .next: return "next"
        case .previous: return "previous"
        case .confirm: return "confirm"
        case .exit: return "exit"
        case .select(let index): return "select_\(index)"
        case .focus: return "focus"
        case .expand: return "expand"
        case .collapse: return "collapse"
        }
    }
}

private extension MaskoSurfaceShortcutScope {
    var timelineName: String {
        switch self {
        case .none: return "none"
        case .focused: return "focused"
        case .visible: return "visible"
        case .modal: return "modal"
        }
    }
}
