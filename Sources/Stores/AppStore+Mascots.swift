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

    private static let maskoForMacCopyDoneKey = "maskoForMacLibraryCopied"
    /// What the mascot says, once, to a person Masko for Mac switched here.
    static let switchedGreeting = "I'm now Masko Agent. Right-click me for the menu."

    /// A person who used Masko for Mac keeps their mascots: at Masko
    /// Agent's first launch after this build, the mascots Masko for Mac
    /// saved on this Mac join the library (`MaskoForMacLibrary`), once.
    ///
    /// On a new install, the mascot that was on screen in Masko for Mac
    /// goes on the desk, and Ko joins the library without his tour. When
    /// that was Ko, or Masko Agent already had mascots, Ko's first launch
    /// runs as for anyone and the others wait in Change mascot.
    ///
    /// A person Masko for Mac's last version switched here (it left a
    /// hand-over) did nothing themselves, so nothing is asked of them: no
    /// tour, the agents they had connected there are connected here, the
    /// sessions open there stay listed, and the mascot says one line about
    /// the change.
    /// Performance: one settings read when done or when Masko for Mac was
    /// never here; otherwise one library read and one file copy per clip,
    /// off the main thread, once.
    func welcomeFromMaskoForMacIfNeeded(
        overlayManager: OverlayManager,
        library: MaskoForMacLibrary = .onThisMac,
        clipDirectory: URL = VideoCache.shared.cacheDir,
        defaultMascot: DefaultMascotService = DefaultMascotService()
    ) async {
        guard !UserDefaults.app.bool(forKey: Self.maskoForMacCopyDoneKey) else { return }
        let (found, handover) = await Task.detached(priority: .utility) {
            (library.read(), library.readHandover())
        }.value
        guard found?.mascots.isEmpty == false || handover != nil else {
            UserDefaults.app.set(true, forKey: Self.maskoForMacCopyDoneKey)
            return
        }
        var sessionsCarried = 0
        if handover != nil {
            UserDefaults.standard.set(true, forKey: FirstLaunchTour.doneKey)
            // The sessions open during the switch stay listed.
            let open = await Task.detached(priority: .utility) { library.readOpenSessions() }.value
            sessionsCarried = sessionStore.adoptOpenSessions(open)
        }
        let copied = await Task.detached(priority: .utility) {
            library.copyPlayable(found?.mascots ?? [], into: clipDirectory)
        }.value
        let newInstall = !hasLibraryMascot
        let own = newInstall ? copied.mascots.first { $0.id == found?.activeMascotId } : nil
        if newInstall, own == nil {
            // Ko first. Offline, the copy waits for the next launch: copied
            // mascots would stop Ko from ever being installed.
            await installDefaultMascotIfNeeded(overlayManager: overlayManager, service: defaultMascot)
            guard hasLibraryMascot else { return }
        }
        let added = mascotStore.addFromMaskoForMac(copied.mascots)
        UserDefaults.app.set(true, forKey: Self.maskoForMacCopyDoneKey)
        let ownOnDesk = own.map { own in added.contains { $0.id == own.id } } ?? false
        if ownOnDesk, let own {
            if let ko = await defaultMascot.fetchDefaultMascot() {
                mascotStore.installPublicRelease(ko)
            }
            useMascot(own.id, overlayManager: overlayManager, reason: "masko_for_mac_copy")
        }
        var reconnected = 0
        if let handover {
            let host = MaskoMCPAppHost(store: self)
            for target in handover.agents.compactMap(AgentConnectionTarget.init(rawValue:)) {
                if await host.setAgentConnected(target, connected: true) == .connected { reconnected += 1 }
            }
            _ = host.say(Self.switchedGreeting, seconds: 12)
        }
        AnalyticsService.shared.track(.macLibraryCopied, properties: [
            "mascots": added.count,
            "clips_present": copied.present,
            "clips_missing": copied.missing,
            "own_mascot_on_desk": ownOnDesk,
            "switched": handover != nil,
            "agents_reconnected": reconnected,
            "sessions_carried": sessionsCarried,
        ])
        print("[masko-agent] from Masko for Mac: \(added.count) mascot(s), \(copied.missing) clip(s) missing, \(reconnected) agent(s) reconnected")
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
