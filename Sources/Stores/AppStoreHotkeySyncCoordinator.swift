import Foundation

@MainActor
protocol AppStoreSessionPhaseObserving: AnyObject {
    var onPhasesChanged: (() -> Void)? { get set }
}

extension SessionStore: AppStoreSessionPhaseObserving {}

@MainActor
final class AppStoreHotkeySyncCoordinator {
    struct OverlayCallbacks {
        var showExpandedRequest: () -> Void
        var showExpandedAsk: (UUID) -> Void
        var showSessionSwitcher: () -> Void
        var updateSessionSwitcher: () -> Void
        var dismissSessionSwitcher: () -> Void
        var isExpandedInteractionActive: () -> Bool
        var repositionForToast: () -> Void
        var surfaceParticipantsChanged: () -> Void

        static let noop = OverlayCallbacks(
            showExpandedRequest: {},
            showExpandedAsk: { _ in },
            showSessionSwitcher: {},
            updateSessionSwitcher: {},
            dismissSessionSwitcher: {},
            isExpandedInteractionActive: { false },
            repositionForToast: {},
            surfaceParticipantsChanged: {}
        )

        var hotkeyCallbacks: ControlHotkeyRouter.OverlayCallbacks {
            ControlHotkeyRouter.OverlayCallbacks(
                showExpandedRequest: showExpandedRequest,
                showExpandedAsk: showExpandedAsk,
                showSessionSwitcher: showSessionSwitcher,
                updateSessionSwitcher: updateSessionSwitcher,
                dismissSessionSwitcher: dismissSessionSwitcher,
                isExpandedInteractionActive: isExpandedInteractionActive
            )
        }
    }

    private let hotkeyManager: GlobalHotkeyManager
    private let sessionSwitcherStore: SessionSwitcherStore
    private let sessionSurface: ControlSessionSurface
    private let interactionSurface: ControlInteractionSurface
    private let focusSurface: ControlFocusSurface
    private let sessionPhases: any AppStoreSessionPhaseObserving
    private let mascotRuntimeSurface: () -> (any MascotOverlayRuntimeSurface)?
    private let callbacks: OverlayCallbacks
    private let router: ControlHotkeyRouter
    private var visibleContentToken: ControlInteractionLifecycleEvents.Token?
    private var toastVisibilityToken: ControlInteractionLifecycleEvents.Token?
    private var installed = false

    init(
        hotkeyManager: GlobalHotkeyManager,
        sessionSwitcherStore: SessionSwitcherStore,
        sessionSurface: ControlSessionSurface,
        interactionSurface: ControlInteractionSurface,
        focusSurface: ControlFocusSurface,
        sessionPhases: any AppStoreSessionPhaseObserving,
        mascotRuntimeSurface: @escaping () -> (any MascotOverlayRuntimeSurface)?,
        callbacks: OverlayCallbacks = .noop
    ) {
        self.hotkeyManager = hotkeyManager
        self.sessionSwitcherStore = sessionSwitcherStore
        self.sessionSurface = sessionSurface
        self.interactionSurface = interactionSurface
        self.focusSurface = focusSurface
        self.sessionPhases = sessionPhases
        self.mascotRuntimeSurface = mascotRuntimeSurface
        self.callbacks = callbacks
        self.router = ControlHotkeyRouter(
            hotkeyManager: hotkeyManager,
            sessionSwitcherStore: sessionSwitcherStore,
            sessionSurface: sessionSurface,
            interactionSurface: interactionSurface,
            focusSurface: focusSurface,
            callbacks: callbacks.hotkeyCallbacks
        )
    }

    func install() {
        guard !installed else { return }
        installed = true

        router.wire()
        sessionPhases.onPhasesChanged = { [weak self] in
            self?.handleSessionPhasesChanged()
        }
        visibleContentToken = interactionSurface.onVisibleContentChanged { [weak self] in
            self?.handleVisibleContentChanged()
        }
        toastVisibilityToken = interactionSurface.onToastVisibilityChanged { [weak self] in
            self?.handleToastVisibilityChanged()
        }
        syncActiveSessionCount()
    }

    func stop() {
        sessionPhases.onPhasesChanged = nil
        if let visibleContentToken {
            interactionSurface.removeLifecycleHandler(visibleContentToken)
            self.visibleContentToken = nil
        }
        if let toastVisibilityToken {
            interactionSurface.removeLifecycleHandler(toastVisibilityToken)
            self.toastVisibilityToken = nil
        }
        installed = false
    }

    var surfaceCommandRegistrations: [MaskoSurfaceCommandRegistration] {
        router.surfaceCommandRegistrations
    }

    func handleSessionPhasesChanged() {
        mascotRuntimeSurface()?.refreshMascotInputSnapshot()
        router.handleSessionPhasesChanged()
    }

    private func handleVisibleContentChanged() {
        callbacks.surfaceParticipantsChanged()
    }

    private func handleToastVisibilityChanged() {
        callbacks.repositionForToast()
        callbacks.surfaceParticipantsChanged()
    }

    private func syncActiveSessionCount() {
        hotkeyManager.activeSessionCount = sessionSurface.activeSessionCount
    }
}
