import AppKit
import SwiftUI

@MainActor
protocol OverlayPresentationCoordinatorHost: AnyObject {
    var presentationHostVisibleFrame: NSRect { get }
    func orderPresentationPermissionPanelFront()
    func repositionPresentationHUD()
    func surfaceParticipationChanged()
    func delegatePresentationWindow(_ panel: NSPanel)
}

@MainActor
final class OverlayPresentationCoordinator: OverlayPresentationSurface {
    typealias DelayedScheduler = @MainActor (
        TimeInterval,
        @escaping @MainActor () -> Void
    ) -> Void

    private let controlInteractionSurface: ControlInteractionSurface
    private let controlFocusSurface: ControlFocusSurface
    private let controlSessionSurface: ControlSessionSurface
    private let hotkeyManager: GlobalHotkeyManager
    private let surfaceRehostingStore: MaskoSurfaceRehostingStore
    private let delayedScheduler: DelayedScheduler
    private let expandedPresenter: OverlayExpandedRequestPresenter
    private weak var host: (any OverlayPresentationCoordinatorHost)?

    private var expandedRequestId: UUID?

    init(
        controlContext: OverlayControlContext,
        host: any OverlayPresentationCoordinatorHost,
        expandedPresenter: OverlayExpandedRequestPresenter,
        delayedScheduler: @escaping DelayedScheduler = OverlayPresentationCoordinator.defaultDelayedScheduler
    ) {
        self.controlInteractionSurface = controlContext.controlInteractionSurface
        self.controlFocusSurface = controlContext.controlFocusSurface
        self.controlSessionSurface = controlContext.controlSessionSurface
        self.hotkeyManager = controlContext.hotkeyManager
        self.surfaceRehostingStore = controlContext.surfaceRehostingStore
        self.expandedPresenter = expandedPresenter
        self.delayedScheduler = delayedScheduler
        self.host = host
    }

    var expandedPanel: NSPanel? {
        expandedPresenter.nsPanel
    }

    var isExpandedInteractionActive: Bool {
        expandedPresenter.isPresented
    }

    var rehostedSurfaceParticipation: MaskoSurfaceParticipation? {
        guard isExpandedInteractionActive else { return nil }
        return controlInteractionSurface.surfaceParticipations.first {
            $0.id == ControlInteractionSurface.interactionSurfaceDefinition.id
        }
    }

    func setExpandedRequestVisible(_ visible: Bool) {
        expandedPresenter.setVisible(visible)
    }

    func dismissIfExpandedRequestResolved(activeRequestIds: Set<UUID>) {
        guard let expandedRequestId,
              !activeRequestIds.contains(expandedRequestId),
              !controlInteractionSurface.hasAsk(interactionId: expandedRequestId) else { return }
        dismissExpandedRequest()
    }

    func showExpandedPermission() {
        if expandedPresenter.isPresented {
            dismissExpandedRequest()
            return
        }

        guard let card = controlInteractionSurface.topVisibleRequestCard,
              let host else { return }

        let permissionId = card.id
        // Answers from this panel report `surface: expanded_card`.
        let view = RequestContentView(
            state: card.state,
            content: card.content,
            mode: .expanded,
            onDecision: { [weak self] decision in
                ControlResponseOrigin.answer(from: .expandedCard) {
                    self?.controlInteractionSurface.decide(interactionId: permissionId, decision)
                }
            },
            onAnswers: { [weak self] answers in
                ControlResponseOrigin.answer(from: .expandedCard) {
                    self?.controlInteractionSurface.submitAnswers(interactionId: permissionId, answers)
                }
            },
            onFeedback: { [weak self] feedback in
                ControlResponseOrigin.answer(from: .expandedCard) {
                    self?.controlInteractionSurface.submitFeedback(interactionId: permissionId, feedback)
                }
            },
            onAllowWithPermissions: { [weak self] suggestions in
                ControlResponseOrigin.answer(from: .expandedCard) {
                    self?.controlInteractionSurface.allowWithPermissions(interactionId: permissionId, suggestions)
                }
            },
            onLater: { [weak self] in
                self?.dismissExpandedRequest()
                self?.controlInteractionSurface.collapse(interactionId: permissionId)
            },
            onDismiss: { [weak self] in
                self?.dismissExpandedRequest()
                ControlResponseOrigin.answer(from: .expandedCard) {
                    self?.controlInteractionSurface.dismissFromOverlay(interactionId: permissionId)
                }
            },
            onToggleMode: { [weak self] in
                self?.dismissExpandedRequest()
            },
            onFocus: { [weak self] in
                self?.controlFocusSurface.focusRequest(interactionId: permissionId, surface: .mascotCard)
            },
            onRequestTextInputFocus: { [weak self] in
                self?.controlInteractionSurface.requestTextInputFocus()
            },
            interactionState: controlInteractionSurface.interactionState(for: permissionId),
            projectName: projectName(forSessionId: card.sessionId)
        )
        .environment(hotkeyManager)

        expandedPresenter.present(
            content: AnyView(view),
            visibleFrame: host.presentationHostVisibleFrame,
            delegateWindow: { [weak host] panel in host?.delegatePresentationWindow(panel) }
        )
        surfaceRehostingStore.setRehosted(
            true,
            surfaceID: ControlInteractionSurface.interactionSurfaceDefinition.id
        )
        wireExpandedPanelKeyboard()

        expandedRequestId = permissionId
        host.surfaceParticipationChanged()
        print("[masko-agent] Expanded permission panel shown")
    }

    func showExpandedAsk(id: UUID) {
        if expandedPresenter.isPresented {
            dismissExpandedRequest()
            return
        }

        guard let card = controlInteractionSurface.askCard(for: id),
              let host else { return }

        let askId = card.id
        let view = RequestContentView(
            state: card.state,
            content: card.content,
            mode: .expanded,
            onDecision: { [weak self] decision in
                guard decision == .deny else { return }
                self?.controlInteractionSurface.cancelAsk(interactionId: askId)
            },
            onAnswers: { [weak self] answers in
                let answer = answers.values.first ?? ""
                self?.controlInteractionSurface.submitAskAnswer(interactionId: askId, rawAnswer: answer)
                self?.dismissExpandedRequest()
            },
            onFeedback: { _ in },
            onAllowWithPermissions: { _ in },
            onLater: { [weak self] in
                self?.dismissExpandedRequest()
                self?.controlInteractionSurface.collapse(interactionId: askId)
            },
            onDismiss: { [weak self] in
                self?.dismissExpandedRequest()
                self?.controlInteractionSurface.cancelAsk(interactionId: askId)
            },
            onToggleMode: { [weak self] in
                self?.dismissExpandedRequest()
            },
            onFocus: {},
            onRequestTextInputFocus: { [weak self] in
                self?.controlInteractionSurface.requestTextInputFocus()
            },
            interactionState: controlInteractionSurface.interactionState(for: askId),
            projectName: nil
        )
        .environment(hotkeyManager)

        expandedPresenter.present(
            content: AnyView(view),
            visibleFrame: host.presentationHostVisibleFrame,
            delegateWindow: { [weak host] panel in host?.delegatePresentationWindow(panel) }
        )
        surfaceRehostingStore.setRehosted(
            true,
            surfaceID: ControlInteractionSurface.interactionSurfaceDefinition.id
        )
        wireExpandedPanelKeyboard()

        expandedRequestId = askId
        host.surfaceParticipationChanged()
        print("[masko-agent] Expanded ask panel shown")
    }

    private func wireExpandedPanelKeyboard() {
        guard let panel = expandedPresenter.nsPanel as? OverlayPanel else { return }
        panel.allowsKeyboardFocus = true
        panel.commandSurfaceID = ControlInteractionSurface.interactionSurfaceDefinition.id
        panel.onKeyDown = { [weak panel, weak hotkeyManager] event in
            guard let panel, let hotkeyManager else { return false }
            return hotkeyManager.handleLocalKeyDown(
                event,
                firstResponder: panel.firstResponder,
                surface: ControlInteractionSurface.interactionSurfaceDefinition
            )
        }
    }

    func dismissExpandedRequest() {
        expandedPresenter.dismiss()
        expandedRequestId = nil
        surfaceRehostingStore.setRehosted(
            false,
            surfaceID: ControlInteractionSurface.interactionSurfaceDefinition.id
        )
        host?.surfaceParticipationChanged()
    }

    func showSessionSwitcher() {
        host?.orderPresentationPermissionPanelFront()
        scheduleHUDReposition(after: 0.05)
        scheduleHUDReposition(after: 0.2)
    }

    func updateSessionSwitcher() {
        scheduleHUDReposition(after: 0)
    }

    func dismissSessionSwitcher() {
        scheduleHUDReposition(after: 0.05)
        scheduleHUDReposition(after: 0.2)
    }

    func repositionForToast() {
        host?.orderPresentationPermissionPanelFront()
        scheduleHUDReposition(after: 0.1)
        scheduleHUDReposition(after: 0.3)
    }

    private func projectName(forSessionId sessionId: String?) -> String? {
        controlSessionSurface.projectName(forSessionId: sessionId)
    }

    private func scheduleHUDReposition(after delay: TimeInterval) {
        delayedScheduler(delay) { [weak host] in
            host?.repositionPresentationHUD()
        }
    }

    private static func defaultDelayedScheduler(
        delay: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            Task { @MainActor in
                action()
            }
        }
    }
}
