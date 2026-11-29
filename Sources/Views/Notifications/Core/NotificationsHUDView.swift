import SwiftUI

/// Stacking container for all overlay notifications. Renders the Control
/// interaction cards for active requests, plugin asks, and toasts.
struct NotificationsHUDView: View {
    /// One question/request at a time: the stacks page instead of piling
    /// up, with arrows to step through the queue.
    @State private var askPage = 0
    @State private var requestPage = 0
    @Environment(GlobalHotkeyManager.self) var hotkeyManager
    let controlSurface: ControlInteractionSurface
    let controlFocusSurface: ControlFocusSurface
    let surfaceDecisionStore: MaskoSurfaceDecisionStore
    let surfaceRehostingStore: MaskoSurfaceRehostingStore

    var body: some View {
        #if DEBUG
        let _ = DebugSwiftUIChanges.isEnabled ? Self._printChanges() : ()
        #endif
        let surface = controlSurface
        let pendingCards = surface.activeRequestCards
        let toastStates = surface.orderedToasts
        let askCards = surface.orderedAskCards
        let requestsVisible = surfaceDecisionStore.isVisible(
            ControlInteractionSurface.interactionSurfaceDefinition.id
        ) && !surfaceRehostingStore.contains(
            ControlInteractionSurface.interactionSurfaceDefinition.id
        )
        let toastsVisible = surfaceDecisionStore.isVisible(
            ControlInteractionSurface.toastSurfaceDefinition.id
        )

        if requestsVisible || toastsVisible {
            VStack(spacing: 4) {
                if requestsVisible {
                    bulkActionsHeader(for: pendingCards)
                }
                if toastsVisible {
                    toastsStack(toastStates)
                }
                if requestsVisible {
                    asksStack(askCards)
                    notificationsStack(for: pendingCards)
                }
            }
            .animation(Motion.standard(Motion.fast), value: hotkeyManager.isCmdHeld)
            .animation(Motion.standard(Motion.fast), value: hotkeyManager.selectedButtonIndex)
            .animation(Motion.standard(), value: surface.animationRevision)
            .animation(Motion.standard(Motion.base), value: toastStates.count)
            .animation(Motion.standard(), value: askCards.count)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func asksStack(_ cards: [ControlInteractionSurface.InteractionCard]) -> some View {
        let index = max(0, min(askPage, cards.count - 1))
        if cards.count > 1 {
            queuePager(index: index, count: cards.count) { askPage = $0 }
        }
        if let card = cards.indices.contains(index) ? cards[index] : cards.first {
            let showShortcuts = hotkeyManager.isCmdHeld
                && hotkeyManager.activeSurfaceCommandID == ControlInteractionSurface.interactionSurfaceDefinition.id
            if card.isCollapsed {
                CollapsedRequestPill(
                    state: card.state,
                    onExpand: { controlSurface.expand(interactionId: card.id) },
                    onAllow: {}, // plugin asks don't have an allow-without-answer path
                    onDeny: { controlSurface.cancelAsk(interactionId: card.id) },
                    onDismiss: { controlSurface.cancelAsk(interactionId: card.id) },
                    onFocus: {},
                    showShortcuts: showShortcuts
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                NotificationView(
                    notification: card.notification,
                    style: .request(RequestPayload(permissionId: card.id, state: card.state)),
                    requestContent: card.content,
                    actions: actions(for: card),
                    mode: .compact,
                    showShortcuts: showShortcuts
                )
                .id(card.id)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    /// Canson pager chrome: arrows + "n / count", stepping the queue one
    /// card at a time.
    @ViewBuilder
    private func queuePager(index: Int, count: Int, set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 10) {
            Button { set(max(0, index - 1)) } label: {
                Image(systemName: "chevron.left")
                    .font(MaskoType.metadata)
                    .foregroundColor(index == 0 ? OverlayStyle.textHint : OverlayStyle.textPrimary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(OverlayStyle.wellBg))
            }
            .buttonStyle(.plain)
            .disabled(index == 0)

            Text("\(index + 1) / \(count)")
                .font(MaskoType.metadata)
                .foregroundColor(OverlayStyle.textMuted)
                .monospacedDigit()

            Button { set(min(count - 1, index + 1)) } label: {
                Image(systemName: "chevron.right")
                    .font(MaskoType.metadata)
                    .foregroundColor(index == count - 1 ? OverlayStyle.textHint : OverlayStyle.textPrimary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(OverlayStyle.wellBg))
            }
            .buttonStyle(.plain)
            .disabled(index == count - 1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(OverlayStyle.cardBg))
        .overlay(Capsule().strokeBorder(OverlayStyle.cardBorder, lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func toastsStack(_ states: [ControlInteractionSurface.ToastInteraction]) -> some View {
        ForEach(states) { state in
            let style = toastStyle(for: state.notification)
            NotificationView(
                notification: state.notification,
                style: style,
                actions: toastActions(for: state.notification),
                mode: .compact,
                showShortcuts: false,
                startedAt: state.startedAt,
                expiresAt: state.expiresAt
            )
            .contentShape(Rectangle())
            .onTapGesture { openSession(state.sessionId, toastId: state.id) }
            .transition(Self.toastTransition)
        }
    }

    /// Toast enter/exit motion: slide 8pt down with fade in over the base
    /// duration, fade out scaling to 0.98 over the medium duration.
    /// Opacity-only when Reduce Motion is on.
    private static var toastTransition: AnyTransition {
        guard !Motion.reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .offset(y: -8)
                .combined(with: .opacity)
                .animation(Motion.standard(Motion.base)),
            removal: .scale(scale: 0.98)
                .combined(with: .opacity)
                .animation(Motion.standard(Motion.medium))
        )
    }

    private func toastStyle(for notification: NotificationMessage) -> NotificationStyle {
        // Category-based compact layouts take priority (taskComplete etc).
        if notification.category == .taskCompleted {
            let badge: ClaudeAccountRegistry.Badge? = notification.payloadType == "agent.account-badge"
                ? notification.decode(ClaudeAccountRegistry.Badge.self)
                : nil
            return .taskComplete(projectName: notification.title, accountBadge: badge)
        }
        // Every other payloadType, built in or caller supplied, shows its
        // title and body.
        return .plain(PlainPayload(title: notification.title, body: notification.body))
    }

    /// A click on a session's toast opens that session (its terminal tab, IDE
    /// window or Claude app conversation) and closes the toast.
    private func openSession(_ sessionId: String?, toastId: UUID) {
        guard let sessionId else { return }
        if controlFocusSurface.focusSession(id: sessionId, surface: .toast) {
            controlSurface.dismissToast(id: toastId)
        }
    }

    private func toastActions(for toast: NotificationMessage) -> NotificationActions {
        let dismiss = { controlSurface.dismissToast(id: toast.id) }
        return NotificationActions(
            decide: { _ in dismiss() },
            answer: { _ in dismiss() },
            feedback: { _ in dismiss() },
            allowWithPermissions: { _ in dismiss() },
            later: dismiss,
            dismiss: dismiss,
            toggleExpanded: {},
            focus: {},
            requestTextInputFocus: {},
            interactionState: { _ in RequestInteractionState() }
        )
    }

    // MARK: - Subviews

    @ViewBuilder
    private func bulkActionsHeader(for cards: [ControlInteractionSurface.InteractionCard]) -> some View {
        let canBulkResolve = cards.allSatisfy(\.supportsBulkResolve)
        if cards.count > 1 && canBulkResolve {
            HStack(spacing: 6) {
                Text("\(cards.count) active")
                    .font(MaskoType.metadata)
                    .foregroundStyle(OverlayStyle.textMuted)
                Spacer()
                Button {
                    ControlResponseOrigin.answer(from: .mascotCard, bulk: true) {
                        controlSurface.resolveAll(decision: .allow)
                    }
                } label: {
                    Text("Allow All")
                        .font(MaskoType.label)
                        .foregroundStyle(OverlayStyle.orange)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button {
                    ControlResponseOrigin.answer(from: .mascotCard, bulk: true) {
                        controlSurface.resolveAll(decision: .deny)
                    }
                } label: {
                    Text("Deny All")
                        .font(MaskoType.label)
                        .foregroundStyle(Constants.destructiveRed)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
        }
    }

    @ViewBuilder
    private func notificationsStack(for cards: [ControlInteractionSurface.InteractionCard]) -> some View {
        let index = max(0, min(requestPage, cards.count - 1))
        if cards.count > 1 {
            queuePager(index: index, count: cards.count) { requestPage = $0 }
        }
        if let card = cards.indices.contains(index) ? cards[index] : cards.first {
            let showShortcuts = hotkeyManager.isCmdHeld
                && hotkeyManager.activeSurfaceCommandID == ControlInteractionSurface.interactionSurfaceDefinition.id

            if card.isCollapsed {
                CollapsedRequestPill(
                    state: card.state,
                    onExpand: { controlSurface.expand(interactionId: card.id) },
                    onAllow: {
                        ControlResponseOrigin.answer(from: .collapsedPill) {
                            controlSurface.decide(interactionId: card.id, .allow)
                        }
                    },
                    onDeny: {
                        ControlResponseOrigin.answer(from: .collapsedPill) {
                            controlSurface.decide(interactionId: card.id, .deny)
                        }
                    },
                    onDismiss: {
                        ControlResponseOrigin.answer(from: .collapsedPill) {
                            controlSurface.dismissFromOverlay(interactionId: card.id)
                        }
                    },
                    onFocus: { focusRequest(card.id, surface: .collapsedPill) },
                    showShortcuts: showShortcuts
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                NotificationView(
                    notification: card.notification,
                    style: .request(RequestPayload(permissionId: card.id, state: card.state)),
                    requestContent: card.content,
                    actions: actions(for: card),
                    mode: .compact,
                    showShortcuts: showShortcuts
                )
                .id(card.id)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    // MARK: - Actions wiring

    /// The card next to the mascot. Its answers report `surface: mascot_card`.
    private func actions(for card: ControlInteractionSurface.InteractionCard) -> NotificationActions {
        NotificationActions(
            decide: { decision in
                switch card.kind {
                case .activeRequest:
                    ControlResponseOrigin.answer(from: .mascotCard) {
                        controlSurface.decide(interactionId: card.id, decision)
                    }
                case .pluginAsk:
                    if decision == .deny { controlSurface.cancelAsk(interactionId: card.id) }
                }
            },
            answer: { answers in
                switch card.kind {
                case .activeRequest:
                    ControlResponseOrigin.answer(from: .mascotCard) {
                        controlSurface.submitAnswers(interactionId: card.id, answers)
                    }
                case .pluginAsk:
                    let answer = answers.values.first ?? ""
                    controlSurface.submitAskAnswer(interactionId: card.id, rawAnswer: answer)
                }
            },
            feedback: { feedback in
                ControlResponseOrigin.answer(from: .mascotCard) {
                    controlSurface.submitFeedback(interactionId: card.id, feedback)
                }
            },
            allowWithPermissions: { suggestions in
                ControlResponseOrigin.answer(from: .mascotCard) {
                    controlSurface.allowWithPermissions(interactionId: card.id, suggestions)
                }
            },
            later: {
                controlSurface.collapse(interactionId: card.id)
            },
            dismiss: {
                switch card.kind {
                case .activeRequest:
                    ControlResponseOrigin.answer(from: .mascotCard) {
                        controlSurface.dismissFromOverlay(interactionId: card.id)
                    }
                case .pluginAsk:
                    controlSurface.cancelAsk(interactionId: card.id)
                }
            },
            toggleExpanded: {
                hotkeyManager.onSurfaceCommand?(.expand)
            },
            focus: { focusRequest(card.id, surface: .mascotCard) },
            requestTextInputFocus: {
                controlSurface.requestTextInputFocus()
            },
            interactionState: {
                controlSurface.interactionState(for: $0)
            }
        )
    }

    private func focusRequest(_ id: UUID, surface: AgentJumpSurface) {
        controlFocusSurface.focusRequest(interactionId: id, surface: surface)
    }
}
