import Foundation

extension AppStore {
    /// Single show/hide toggle shared by the menu bar's Show mascot and the
    /// global hide-mascot hotkey so the paths can never diverge. `source`
    /// names the control: hotkey or menu_bar.
    func toggleMascotOverlay(_ overlayManager: OverlayManager, source: String) {
        let wasSnoozed = overlayManager.isSnoozed
        if overlayManager.isOverlayEnabled {
            overlayManager.disableOverlay()
            trackOverlayVisibility(shown: false, source: source, wasSnoozed: wasSnoozed)
        } else {
            showOverlay(overlayManager)
            trackOverlayVisibility(shown: true, source: source, wasSnoozed: wasSnoozed)
        }
    }

    /// The menu bar's Show mascot: ends a snooze, then shows the mascot.
    /// Hidden means off (Show mascot, the hide shortcut) or snoozed (the
    /// quick actions); turning the mascot off and on again ends a snooze.
    func showMascotOverlay(_ overlayManager: OverlayManager, source: String) {
        let wasSnoozed = overlayManager.isSnoozed
        if overlayManager.isOverlayEnabled, overlayManager.isSnoozed {
            overlayManager.disableOverlay()
        }
        guard !overlayManager.isOverlayEnabled else { return }
        showOverlay(overlayManager)
        trackOverlayVisibility(shown: true, source: source, wasSnoozed: wasSnoozed)
    }

    /// Takes the mascot off the desk, as the menu bar's toggle does when
    /// it is on. Nothing happens when it is already off. `showsWayBack`
    /// leaves a short notice saying the menu bar icon brings it back, for
    /// Hide chosen on the mascot itself.
    func hideMascotOverlay(_ overlayManager: OverlayManager, source: String, showsWayBack: Bool = false) {
        guard overlayManager.isOverlayEnabled else { return }
        let wasSnoozed = overlayManager.isSnoozed
        if showsWayBack {
            overlayManager.hideOverlayWithNotice()
        } else {
            overlayManager.disableOverlay()
        }
        trackOverlayVisibility(shown: false, source: source, wasSnoozed: wasSnoozed)
    }

    private func showOverlay(_ overlayManager: OverlayManager) {
        overlayManager.enableOverlay()
        overlayManager.restoreIfNeeded()
        syncActiveMascotIdentity(fromVisibleConfig: overlayManager.currentConfig)
    }

    private func trackOverlayVisibility(shown: Bool, source: String, wasSnoozed: Bool) {
        AnalyticsService.shared.track(.mascotPauseChanged, properties: [
            "action": shown ? "shown" : "hidden",
            "source": source,
            "was_snoozed": wasSnoozed,
        ])
    }
}
