import Foundation

/// Control router for global hotkey actions.
///
/// AppStore wires system services and overlay callbacks. This router owns the
/// behavior behind card selection, confirm, dismiss, collapse, expansion, and
/// session-switcher focus routing.
@MainActor
final class ControlHotkeyRouter {
    struct OverlayCallbacks {
        var showExpandedRequest: () -> Void
        var showExpandedAsk: (UUID) -> Void
        var showSessionSwitcher: () -> Void
        var updateSessionSwitcher: () -> Void
        var dismissSessionSwitcher: () -> Void
        var isExpandedInteractionActive: () -> Bool

        static let noop = OverlayCallbacks(
            showExpandedRequest: {},
            showExpandedAsk: { _ in },
            showSessionSwitcher: {},
            updateSessionSwitcher: {},
            dismissSessionSwitcher: {},
            isExpandedInteractionActive: { false }
        )
    }

    private let hotkeyManager: GlobalHotkeyManager
    private let sessionSwitcherStore: SessionSwitcherStore
    private let sessionSurface: ControlSessionSurface
    private let interactionSurface: ControlInteractionSurface
    private let focusSurface: ControlFocusSurface
    private let callbacks: OverlayCallbacks

    init(
        hotkeyManager: GlobalHotkeyManager,
        sessionSwitcherStore: SessionSwitcherStore,
        sessionSurface: ControlSessionSurface,
        interactionSurface: ControlInteractionSurface,
        focusSurface: ControlFocusSurface,
        callbacks: OverlayCallbacks = .noop
    ) {
        self.hotkeyManager = hotkeyManager
        self.sessionSwitcherStore = sessionSwitcherStore
        self.sessionSurface = sessionSurface
        self.interactionSurface = interactionSurface
        self.focusSurface = focusSurface
        self.callbacks = callbacks
    }

    func wire() {
        sessionSwitcherStore.onTapConfirm = { [weak self] sessionId in
            self?.confirmSession(id: sessionId)
        }

        sessionSwitcherStore.onAutoDismiss = { [weak self] in
            self?.callbacks.dismissSessionSwitcher()
        }

        hotkeyManager.onSessionSwitcherOpen = { [weak self] in
            self?.openSessionSwitcher()
        }

        hotkeyManager.onToggleFocus = { [weak self] in
            self?.focusSurface.focusCurrentTarget(surface: .shortcut)
        }

    }

    var surfaceCommandRegistrations: [MaskoSurfaceCommandRegistration] {
        [
            MaskoSurfaceCommandRegistration(
                definition: SessionSwitcherStore.surfaceDefinition,
                handler: { [weak self] in self?.handleSessionSwitcherCommand($0) ?? false }
            ),
            MaskoSurfaceCommandRegistration(
                definition: ControlInteractionSurface.interactionSurfaceDefinition,
                handler: { [weak self] in self?.handleInteractionCommand($0) ?? false }
            ),
            MaskoSurfaceCommandRegistration(
                definition: ControlInteractionSurface.toastSurfaceDefinition,
                handler: { [weak self] in self?.handleToastCommand($0) ?? false }
            ),
        ]
    }

    @discardableResult
    func handleSessionSwitcherCommand(_ command: MaskoSurfaceCommand) -> Bool {
        switch command {
        case .next:
            selectNextSession()
        case .previous:
            selectPreviousSession()
        case .confirm:
            confirmSessionSwitcher()
        case .exit:
            dismissSessionSwitcher()
        case .select(let index):
            selectSession(index: index)
        case .focus:
            focusSurface.focusCurrentTarget(surface: .cardShortcut)
        case .expand, .collapse:
            return false
        }
        return true
    }

    @discardableResult
    func handleInteractionCommand(_ command: MaskoSurfaceCommand) -> Bool {
        if callbacks.isExpandedInteractionActive() {
            return handleExpandedInteractionCommand(command)
        }
        switch command {
        case .confirm:
            hotkeyManager.confirmTrigger += 1
        case .exit:
            // ⌘Esc answers the top card next to the mascot: a deny, or a
            // dismiss on a native-prompt agent.
            ControlResponseOrigin.answer(from: .mascotCard, input: .shortcut) {
                interactionSurface.dismissTopRequestFromOverlayOrDeny()
            }
        case .select(let index):
            toggleSelectedButton(index)
        case .focus:
            focusSurface.focusCurrentTarget(surface: .cardShortcut)
        case .expand:
            expandTopRequest()
        case .collapse:
            collapseOrExpandTopRequest()
        case .next, .previous:
            return false
        }
        return true
    }

    @discardableResult
    private func handleExpandedInteractionCommand(_ command: MaskoSurfaceCommand) -> Bool {
        switch command {
        case .confirm:
            hotkeyManager.confirmTrigger += 1
        case .exit:
            callbacks.showExpandedRequest()
        case .select(let index):
            toggleSelectedButton(index)
        case .focus:
            focusSurface.focusCurrentTarget(surface: .cardShortcut)
        case .collapse:
            callbacks.showExpandedRequest()
            interactionSurface.toggleTopCollapse()
        case .expand:
            expandTopRequest()
        case .next, .previous:
            return false
        }
        return true
    }

    @discardableResult
    func handleToastCommand(_ command: MaskoSurfaceCommand) -> Bool {
        switch command {
        case .confirm, .exit:
            interactionSurface.dismissOldestToast()
        case .focus:
            focusSurface.focusCurrentTarget(surface: .cardShortcut)
        case .next, .previous, .select, .expand, .collapse:
            return false
        }
        return true
    }

    func handleSessionPhasesChanged() {
        let sessions = sessionSurface.activeSessionSwitcherItems
        hotkeyManager.activeSessionCount = sessions.count

        guard sessionSwitcherStore.isActive else { return }
        if sessions.count < 2 {
            sessionSwitcherStore.close()
            callbacks.dismissSessionSwitcher()
        } else {
            sessionSwitcherStore.refresh(sessions: sessions)
            callbacks.updateSessionSwitcher()
        }
    }

    private func openSessionSwitcher() {
        sessionSwitcherStore.open(sessions: sessionSurface.activeSessionSwitcherItems)
        callbacks.showSessionSwitcher()
    }

    private func selectNextSession() {
        sessionSwitcherStore.selectNext()
        callbacks.updateSessionSwitcher()
    }

    private func selectPreviousSession() {
        sessionSwitcherStore.selectPrevious()
        callbacks.updateSessionSwitcher()
    }

    private func selectSession(index: Int) {
        sessionSwitcherStore.selectIndex(index)
        trackSessionSwitcherConfirmed(selectionMethod: "digit")
        if let sessionId = sessionSwitcherStore.confirm() {
            focusSurface.focusSession(id: sessionId, surface: .shortcut)
        }
        callbacks.dismissSessionSwitcher()
    }

    private func confirmSessionSwitcher() {
        trackSessionSwitcherConfirmed(selectionMethod: "hotkey_confirm")
        if let sessionId = sessionSwitcherStore.confirm() {
            focusSurface.focusSession(id: sessionId, surface: .shortcut)
        }
        callbacks.dismissSessionSwitcher()
    }

    private func dismissSessionSwitcher() {
        sessionSwitcherStore.close()
        callbacks.dismissSessionSwitcher()
    }

    private func collapseOrExpandTopRequest() {
        interactionSurface.toggleTopCollapse()
    }

    private func expandTopRequest() {
        switch interactionSurface.topExpansionTarget() {
        case .activeRequest:
            callbacks.showExpandedRequest()
        case .ask(let id):
            callbacks.showExpandedAsk(id)
        case nil:
            break
        }
    }

    private func confirmSession(id sessionId: String) {
        trackSessionSwitcherConfirmed(selectionMethod: "click")
        sessionSwitcherStore.close()
        focusSurface.focusSession(id: sessionId, surface: .shortcut)
        callbacks.dismissSessionSwitcher()
    }

    private func trackSessionSwitcherConfirmed(selectionMethod: String) {
        AnalyticsService.shared.track(.sessionSwitcherConfirmed, properties: [
            "session_count": sessionSwitcherStore.sessions.count,
            "selected_index": sessionSwitcherStore.selectedIndex,
            "selection_method": selectionMethod,
        ])
    }

    private func toggleSelectedButton(_ index: Int) {
        if hotkeyManager.selectedButtonIndex == index {
            hotkeyManager.selectedButtonIndex = nil
        } else {
            hotkeyManager.selectedButtonIndex = index
        }
    }
}
