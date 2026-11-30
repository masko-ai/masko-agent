import Foundation

/// Control-facing read/action surface for overlay and notification UI.
///
/// The store-backed composition supplies the read model, the action router
/// and channel ports. Views and hotkeys use this surface so interaction reads and
/// responses stay on the Control side of the boundary.
@Observable
@MainActor
final class ControlInteractionSurface {
    nonisolated static let interactionSurfaceDefinition = MaskoSurfaceDefinition(
        id: "host.interaction-request",
        archetype: .panel,
        keyboardPolicy: .modal,
        cardinality: .oneQueued,
        shortcutScope: .modal,
        shortcuts: [
            .confirm, .exit, .select, .focus, .expand, .collapse,
            .activationDelay, .configuredShortcuts
        ]
    )
    nonisolated static let toastSurfaceDefinition = MaskoSurfaceDefinition(
        id: "host.toast",
        archetype: .notice,
        cardinality: .stack(limit: 3),
        shortcutScope: .visible,
        shortcuts: [
            .confirm, .exit, .focus, .unmodifiedExit,
            .activationDelay, .configuredShortcuts
        ]
    )
    private nonisolated static let interactionPriority: Double = 85
    struct ToastFocusTarget: Equatable {
        let toastId: UUID
        let sessionId: String
    }

    struct ToastInteraction: Identifiable, Equatable {
        let id: UUID
        let notification: NotificationMessage
        let startedAt: Date
        let expiresAt: Date
        let sessionId: String?
    }

    struct InteractionCard: Identifiable {
        let id: UUID
        let notification: NotificationMessage
        let state: InteractionDisplayState
        let content: InteractionDisplayContent
        let sessionId: String?
        let isCollapsed: Bool
        let isShortcutTarget: Bool

        var supportsBulkResolve: Bool {
            state.supportsPermissionResponse
        }
    }

    private let readModel: NotificationStore
    private let actionRouter: InteractionActionRouter
    private let lifecycleEvents: ControlInteractionLifecycleEvents
    private let notificationChannel: NotificationChannel
    private let toastSelectionTracker = MaskoSurfaceProjectionSelectionTracker()
    private var presentationChangeToken: ControlInteractionLifecycleEvents.Token?
    private(set) var presentationRevision = 0

    init(
        readModel: NotificationStore,
        actionRouter: InteractionActionRouter,
        lifecycleEvents: ControlInteractionLifecycleEvents,
        notificationChannel: NotificationChannel
    ) {
        self.readModel = readModel
        self.actionRouter = actionRouter
        self.lifecycleEvents = lifecycleEvents
        self.notificationChannel = notificationChannel
        presentationChangeToken = lifecycleEvents.onVisibleContentChanged { [weak self] in
            self?.presentationRevision &+= 1
        }
    }

    var activeRequestNotificationCount: Int {
        readModel.activeRequestNotificationIds.count
    }

    func activeRequestNotificationCount(allowedSourceAppIds: Set<String>?) -> Int {
        guard let allowedSourceAppIds else { return activeRequestNotificationCount }
        return readModel.activeInteractionDisplays.filter {
            allowedSourceAppIds.contains($0.notification.sourceId)
        }.count
    }

    var activeRequestSourceIds: Set<String> {
        Set(readModel.activeInteractionDisplays.map { $0.notification.sourceId })
    }

    func activeRequestSourceIds(allowedSourceAppIds: Set<String>?) -> Set<String> {
        guard let allowedSourceAppIds else { return activeRequestSourceIds }
        return Set(readModel.activeInteractionDisplays.compactMap { display in
            let sourceId = display.notification.sourceId
            return allowedSourceAppIds.contains(sourceId) ? sourceId : nil
        })
    }

    /// The approvals waiting now, with the agent session each came from.
    var activeApprovals: [(id: UUID, sessionId: String?)] {
        readModel.activeInteractionDisplays.map { ($0.id, $0.sessionId) }
    }

    var activeRequestIds: Set<UUID> {
        Set(readModel.activeRequestNotificationIds)
    }

    var orderedToasts: [ToastInteraction] {
        readModel.orderedToastEntries.map {
            ToastInteraction(
                id: $0.notification.id,
                notification: $0.notification,
                startedAt: $0.startedAt,
                expiresAt: $0.expiresAt,
                sessionId: $0.sessionId
            )
        }
    }

    var activeRequestCards: [InteractionCard] {
        let displays = readModel.activeInteractionDisplays
        let firstNonCollapsedId = displays.first { !readModel.collapsed.contains($0.id) }?.id
        let firstCollapsedId: UUID? = firstNonCollapsedId == nil ? displays.first?.id : nil

        return Array(displays.map { display in
            InteractionCard(
                id: display.id,
                notification: display.notification,
                state: display.state,
                content: display.content,
                sessionId: display.sessionId,
                isCollapsed: readModel.collapsed.contains(display.id),
                isShortcutTarget: display.id == firstNonCollapsedId || display.id == firstCollapsedId
            )
        }
        .reversed())
    }

    var topVisibleRequestCard: InteractionCard? {
        guard let display = readModel.activeInteractionDisplays.first(where: { !readModel.collapsed.contains($0.id) }) else {
            return nil
        }
        return InteractionCard(
            id: display.id,
            notification: display.notification,
            state: display.state,
            content: display.content,
            sessionId: display.sessionId,
            isCollapsed: false,
            isShortcutTarget: true
        )
    }

    var animationRevision: Int {
        readModel.interactionRevision
    }

    var surfaceParticipations: [MaskoSurfaceParticipation] {
        let toasts = readModel.orderedToastEntries
        let hasVisibleRequests = !readModel.activeInteractionDisplays.isEmpty
        toastSelectionTracker.record(
            candidates: toasts.compactMap(\.lifecycleIdentity),
            selectedPresentationIds: Set(
                toasts.compactMap { $0.lifecycleIdentity?.presentationId }
            ),
            source: "host-toast-selector",
            rendererSurfaceId: Self.toastSurfaceDefinition.id
        )
        var participations: [MaskoSurfaceParticipation] = []
        if hasVisibleRequests {
            participations.append(MaskoSurfaceParticipation(
                definition: Self.interactionSurfaceDefinition,
                attention: MaskoSurfaceAttention(
                    mode: .interrupt,
                    priority: Self.interactionPriority
                )
            ))
        }
        if let toast = toasts.max(by: {
            $0.notification.priority.surfacePriority < $1.notification.priority.surfacePriority
        }) {
            participations.append(MaskoSurfaceParticipation(
                definition: Self.toastSurfaceDefinition,
                attention: MaskoSurfaceAttention(
                    mode: toast.notification.priority == .urgent ? .interrupt : .background,
                    priority: toast.notification.priority.surfacePriority
                ),
                lifecycleIdentity: toast.lifecycleIdentity
            ))
        }
        return participations
    }

    @discardableResult
    func onActiveRequestsChanged(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token {
        lifecycleEvents.onActiveRequestsChanged(handler)
    }

    @discardableResult
    func onActiveRequestCountChanged(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token {
        lifecycleEvents.onActiveRequestCountChanged(handler)
    }

    @discardableResult
    func onVisibleContentChanged(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token {
        lifecycleEvents.onVisibleContentChanged(handler)
    }

    @discardableResult
    func onToastVisibilityChanged(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token {
        lifecycleEvents.onToastVisibilityChanged(handler)
    }

    @discardableResult
    func onResolved(
        _ handler: @escaping (InteractionResolution, ResolutionOutcome) -> Void
    ) -> ControlInteractionLifecycleEvents.Token {
        lifecycleEvents.onResolved(handler)
    }

    @discardableResult
    func onRequestTextInputFocus(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token {
        lifecycleEvents.onRequestTextInputFocus(handler)
    }

    func removeLifecycleHandler(_ token: ControlInteractionLifecycleEvents.Token) {
        lifecycleEvents.remove(token)
    }

    func isCollapsed(_ id: UUID) -> Bool {
        readModel.collapsed.contains(id)
    }

    func interactionState(for id: UUID) -> RequestInteractionState {
        readModel.interactionState(for: id)
    }

    /// Whether a request card is showing uncollapsed, so it can open in the
    /// expanded panel.
    var hasExpandableRequest: Bool {
        readModel.activeInteractionDisplays.contains { !readModel.collapsed.contains($0.id) }
    }

    func topFocusableRequestId() -> UUID? {
        readModel.activeInteractionDisplays.first?.id
    }

    func topFocusableToast() -> ToastFocusTarget? {
        guard let toast = orderedToasts.first,
              let sessionId = toast.sessionId else {
            return nil
        }
        return ToastFocusTarget(toastId: toast.id, sessionId: sessionId)
    }

    func dismissOldestToast() {
        guard let id = readModel.oldestToastId else { return }
        dismissToast(id: id)
    }

    func dismissToast(id: UUID) {
        notificationChannel.dismissToast(id: id)
    }

    func dismissTopRequestFromOverlayOrDeny() {
        actionRouter.dismissTopRequestFromOverlayOrDeny()
    }

    func toggleTopCollapse() {
        if let requestId = readModel.firstVisibleActiveRequestId {
            actionRouter.collapse(interactionId: requestId)
        } else if let requestId = readModel.firstActiveRequestId {
            actionRouter.expand(interactionId: requestId)
        }
    }

    func decide(interactionId: UUID, _ decision: PermissionDecision) {
        actionRouter.decide(interactionId: interactionId, decision)
    }

    func submitAnswers(interactionId: UUID, _ answers: [String: String]) {
        actionRouter.submitAnswers(interactionId: interactionId, answers)
    }

    func submitFeedback(interactionId: UUID, _ feedback: String) {
        actionRouter.submitFeedback(interactionId: interactionId, feedback)
    }

    func allowWithPermissions(interactionId: UUID, _ suggestions: [PermissionSuggestion]) {
        actionRouter.allowWithPermissions(interactionId: interactionId, suggestions)
    }

    func collapse(interactionId: UUID) {
        actionRouter.collapse(interactionId: interactionId)
    }

    func expand(interactionId: UUID) {
        actionRouter.expand(interactionId: interactionId)
    }

    func dismissFromOverlay(interactionId: UUID) {
        actionRouter.dismissFromOverlay(interactionId: interactionId)
    }

    func requestTextInputFocus() {
        lifecycleEvents.emitRequestTextInputFocus()
    }

    func resolveAll(decision: PermissionDecision) {
        actionRouter.resolveAll(decision: decision)
    }
}

private extension NotificationPriority {
    var surfacePriority: Double {
        switch self {
        case .low: return 45
        case .normal: return 55
        case .high: return 65
        case .urgent: return 85
        }
    }
}
