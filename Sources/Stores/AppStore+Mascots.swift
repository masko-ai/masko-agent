import Foundation

extension AppStore {
    /// The one activation path every picker uses (Change mascot, "Add to
    /// Mac", a dev install): turns the mascot on when it is off, finds
    /// the saved mascot, and shows it.
    func useMascot(_ mascotId: UUID, overlayManager: OverlayManager, reason: String) {
        guard let mascot = mascotStore.mascots.first(where: { $0.id == mascotId }) else { return }
        // Before startup resolves the desk mascot the overlay runtime does
        // not exist: Use only picks the mascot, startup restores it.
        guard startupMascotResolved else {
            setActiveMascotId(mascot.id)
            overlayManager.updatePersistentOverlayConfig(mascot.config)
            mascotPickedDuringStartup = mascot.id
            return
        }
        if !overlayManager.isOverlayEnabled {
            overlayManager.enableOverlay()
        }
        setActiveMascotId(mascot.id)
        overlayManager.showOverlayWithConfig(mascot.config, reason: reason)
        syncActiveMascotIdentity(fromVisibleConfig: overlayManager.currentConfig)
        startFirstLaunchTourIfNeeded(config: mascot.config, overlayManager: overlayManager)
    }

    /// Shows the mascot picked with Use while startup ran, unless startup
    /// already restored it on the desk.
    func showMascotPickedDuringStartup(overlayManager: OverlayManager) {
        guard let mascotId = mascotPickedDuringStartup else { return }
        mascotPickedDuringStartup = nil
        if overlayManager.isOverlayActive,
           let mascot = mascotStore.mascots.first(where: { $0.id == mascotId }),
           overlayManager.currentConfig?.name == mascot.config.name {
            setActiveMascotId(mascot.id)
            syncActiveMascotIdentity(fromVisibleConfig: overlayManager.currentConfig)
            return
        }
        useMascot(mascotId, overlayManager: overlayManager, reason: "picked_during_startup")
    }

    /// A Mac with no mascot (first launch, or an account with none yet)
    /// starts with Ko, with no sign-in. Ko goes on the desk once its first
    /// loop is ready, so it never shows blank; a person who turned the
    /// mascot off keeps it off. Offline, nothing changes and the next
    /// library poll tries again.
    /// Performance: nothing while the library has a mascot; otherwise the
    /// `DefaultMascotService` GETs and one first-loop download.
    func installDefaultMascotIfNeeded(
        overlayManager: OverlayManager,
        service: DefaultMascotService = DefaultMascotService()
    ) async {
        guard !isInstallingDefaultMascot, !hasLibraryMascot else { return }
        isInstallingDefaultMascot = true
        defer { isInstallingDefaultMascot = false }
        guard let ko = await service.fetchDefaultMascot(), !hasLibraryMascot,
              let mascot = mascotStore.installPublicRelease(ko) else { return }
        _ = await VideoCache.shared.preloadInitialLoop(in: mascot.config)
        if overlayManager.isOverlayEnabled || !overlayManager.hasEverActivatedMascot {
            useMascot(mascot.id, overlayManager: overlayManager, reason: "default_mascot")
        } else {
            setActiveMascotId(mascot.id)
            overlayManager.updatePersistentOverlayConfig(mascot.config)
        }
    }

    private var hasLibraryMascot: Bool {
        mascotStore.mascots.contains(where: \.isAllowedLibraryMascot)
    }
}

/// A mascot's picture for the Change mascot chips: the transparent
/// thumbnail of its first pose. Pure.
enum MascotThumbnail {
    static func url(for config: MaskoAnimationConfig) -> URL? {
        config.nodes
            .first { $0.id == config.initialNode }?
            .transparentThumbnailUrl
            .flatMap(URL.init(string:))
    }
}
