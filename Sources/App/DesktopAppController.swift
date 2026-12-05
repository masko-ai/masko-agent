import AppKit
import CryptoKit
import Foundation

/// The app shell of the menu bar app: it owns the stores, starts the
/// runtime at launch with or without a Masko account, and handles masko://
/// links (sign-in callbacks and "Add to Mac"). Notices and the account
/// switch question show as macOS alerts (`DesktopAlertPresenter`).
@MainActor
final class DesktopAppController {
    let appStore: AppStore
    let overlayManager: OverlayManager
    let appUpdater: AppUpdater
    private let notices = DesktopAlertPresenter()

    /// The link waiting for sign-in, with its `play` flag.
    private var pendingDesktopAuthorization: DesktopAuthorizationDeepLink?
    private var recentMaskoURLFingerprints: [String: Date] = [:]
    private var isStartingApplicationRuntime = false

    /// Nil arguments take the live store, overlay and updater.
    init(
        appStore: AppStore? = nil,
        overlayManager: OverlayManager? = nil,
        appUpdater: AppUpdater? = nil
    ) {
        self.appStore = appStore ?? AppStore()
        self.overlayManager = overlayManager ?? OverlayManager()
        self.appUpdater = appUpdater ?? .live()
    }

    // MARK: - Runtime start

    func startApplicationRuntimeIfNeeded() async {
        DiagnosticBreadcrumbs.mark("runtime.start_if_needed.begin", [
            "is_running": appStore.isRunning,
        ])
        guard !appStore.isRunning, !isStartingApplicationRuntime else { return }
        isStartingApplicationRuntime = true
        defer { isStartingApplicationRuntime = false }
        await AuthService.shared.retryPendingCredentialRevocations()
        let cachedUserId = AuthService.shared.userId
        let authValidation = await AuthService.shared.validateStoredSessionOnLaunch()
        if authValidation == .rejected {
            overlayManager.resetMascotStateForAccountChange()
            appStore.resetAccountStorageAfterSignOut(previousUserId: cachedUserId)
        }
        if let userId = AuthService.shared.userId {
            AnalyticsService.shared.linkToUser(userId: userId)
        }
        Self.installOverlayComposition(
            appStore: appStore,
            overlayManager: overlayManager
        )
        // Global ⌃⌥H toggles the mascot's visibility (same as the menu bar's
        // Show mascot).
        appStore.hotkeyManager.onToggleHideMascot = { [appStore, overlayManager] in
            appStore.toggleMascotOverlay(overlayManager, source: "hotkey")
        }
        // The token file and the token-sending hook-sender must be in place
        // before the local server starts requiring the token on /hook.
        await Task.detached(priority: .userInitiated) {
            LocalAgentLink.prepareForLaunch()
        }.value
        await appStore.start()
        if let userId = AuthService.shared.userId {
            DiagnosticBreadcrumbs.mark("runtime.prepare_account_storage.begin")
            let accountChanged = await appStore.prepareAccountStorageAfterSignIn(userId: userId)
            DiagnosticBreadcrumbs.mark("runtime.prepare_account_storage.end", [
                "account_changed": accountChanged,
            ])
            if accountChanged {
                await appStore.reconcileVisibleMascotAfterAccountChange(overlayManager: overlayManager)
            } else {
                await appStore.syncAccountLibraryAfterSignIn(overlayManager: overlayManager)
                overlayManager.restoreIfNeeded()
                appStore.syncActiveMascotIdentity(fromVisibleConfig: overlayManager.currentConfig)
            }
        } else {
            appStore.reconcileActiveMascotAfterLibrarySync(
                overlayManager: overlayManager,
                activateIfNeeded: true
            )
            overlayManager.restoreIfNeeded()
            appStore.syncActiveMascotIdentity(fromVisibleConfig: overlayManager.currentConfig)
        }
        appStore.markStartupMascotResolved()
        appStore.showMascotPickedDuringStartup(overlayManager: overlayManager)
        showStartupMascotIfNeeded()
        // A person coming from Masko for Mac keeps their mascots.
        await appStore.welcomeFromMaskoForMacIfNeeded(overlayManager: overlayManager)
        // A Mac with no mascot yet (first launch) gets Ko. Offline, the
        // library poll below tries again.
        await appStore.installDefaultMascotIfNeeded(overlayManager: overlayManager)
        await synchronizeInstalledRuntimeInventory()

        // Sync any marketplace mascots the user owns but hasn't installed on
        // this Mac yet. Also polls existing installs for newer mascot_versions.
        Task.detached(priority: .utility) { [appStore, overlayManager] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await appStore.refreshMascotUpdates(overlayManager: overlayManager)
            await self.synchronizeInstalledRuntimeInventory()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30 * 60 * 1_000_000_000)
                await appStore.installDefaultMascotIfNeeded(overlayManager: overlayManager)
                await appStore.refreshMascotUpdates(overlayManager: overlayManager)
                await self.synchronizeInstalledRuntimeInventory()
            }
        }

        // A ready update installs (and restarts Masko) only when nothing
        // would be cut off: no agent request waiting, nobody typing in a
        // Masko card.
        appUpdater.currentMoment = { [appStore] in
            AppUpdateMoment(
                requestWaiting: appStore.controlInteractionSurface.activeRequestNotificationCount > 0,
                // A mascot panel can stay key while another app is in front.
                typingInMasko: NSApp.isActive && NSApp.keyWindow != nil
            )
        }

        // A fresh app-update check shortly after launch, then one every 15
        // minutes and on every wake.
        Task.detached(priority: .utility) { [appUpdater] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            await MainActor.run {
                _ = appUpdater.checkInBackground()
                appUpdater.startBackgroundChecks()
            }
        }
    }

    /// Display fallback: when a mascot is already in the library and the
    /// mascot is on but nothing shows yet, show the preferred one.
    private func showStartupMascotIfNeeded() {
        guard overlayManager.isOverlayEnabled,
              !overlayManager.isOverlayActive,
              !overlayManager.hasEverActivatedMascot,
              let config = OverlayManager.startupMascotConfig(from: appStore.mascotStore.mascots) else { return }
        overlayManager.showOverlayWithConfig(config, reason: "startup_fallback")
        if let mascot = appStore.mascotStore.mascots.first(where: { $0.config.name == config.name }) {
            appStore.setActiveMascotId(mascot.id)
        }
        appStore.syncActiveMascotIdentity(fromVisibleConfig: overlayManager.currentConfig)
    }

    // MARK: - masko:// links

    /// Handle the masko-agent:// URL scheme (masko-agent-dev:// for dev
    /// builds). `masko://` belongs to Masko for Mac and never reaches us.
    ///
    ///   masko-agent://open?code=X                       - secure install/preview authorization
    ///   masko-agent://open?code=X&play=1                - the same, then puts the mascot on the desk
    ///   masko-agent://install/marketplace/id/{listingId}?slug=X&token=dsk_Y
    ///                                                   - web "Open in Desktop", redeemed as
    ///                                                     the same secure authorization
    ///   masko-agent://auth?code=X&state=Y               - one-time sign-in callback
    ///   masko-agent://add?link=<release link>           - adds that mascot and shows it
    ///   masko-agent://install, trial, billing           - masko.ai opens instead
    func handleMaskoURL(_ url: URL) {
        guard let scheme = url.scheme, Constants.acceptedURLSchemes.contains(scheme) else { return }
        guard shouldHandleMaskoURL(url) else {
            print("[masko-agent] ignored duplicate Masko URL delivery")
            return
        }
        print("[masko-agent] handleMaskoURL \(AppDelegate.sanitizedURLForLog(url))")

        if let link = DesktopAuthorizationDeepLink(url: url) {
            Task { @MainActor in
                await handleDesktopAuthorization(link)
            }
            return
        }

        switch url.host {
        case "billing", "install", "trial":
            // In-app installs, trials and checkout are gone: buying and
            // picking a mascot happen on the web, so old links and Stripe
            // return URLs open masko.ai.
            print("[masko-agent] \(url.host ?? "") link opens masko.ai")
            if let site = URL(string: Constants.maskoBaseURL) {
                NSWorkspace.shared.open(site)
            }
        case "add":
            // masko-agent://add?link=<release link>: the same as add_mascot,
            // for a link someone clicks in an email or a page.
            let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "link" })?.value ?? ""
            Task { @MainActor in
                await addMascotFromLink(raw)
            }
        case "open":
            print("[masko-agent] ignoring malformed secure deep link")
        case "auth":
            // masko://auth?code=xxx&state=yyy - one-time callback from browser sign-in.
            // Inspect before committing. If the browser is signed in as a
            // different account, keep the current desktop account bound until
            // the user explicitly confirms the switch.
            Task { @MainActor in
                await handleAuthCallback(url)
            }
        default:
            break
        }
    }

    private func handleAuthCallback(_ url: URL) async {
        switch await AuthService.shared.evaluatePendingSession(fromCallback: url) {
        case let .failure(failure):
            showAuthCallbackFailure(failure)
            return
        case let .success(session):
            let currentUserId = AuthService.shared.userId
            if AuthService.shared.isSignedIn,
               let currentUserId,
               currentUserId != session.userId {
                let switches = notices.confirmAccountSwitch(
                    currentAccount: AuthService.shared.userEmail ?? currentUserId,
                    browserAccount: session.email
                )
                if switches {
                    await confirmAccountSwitch(to: session, previousUserId: currentUserId)
                } else {
                    await AuthService.shared.discardPendingSession(session)
                }
                return
            }

            guard await AuthService.shared.activatePendingSession(session) else {
                notices.show(
                    title: "Could not save your account",
                    message: "Masko could not store the Desktop credential securely on this Mac. Try signing in again."
                )
                DesktopNoticeFailure(operation: .accountSave, reason: .keychain).report()
                return
            }
            AnalyticsService.shared.track(.signedIn, properties: [
                "account_switched": false,
            ])
            AnalyticsService.shared.flush()
            let accountChanged = await appStore.prepareAccountStorageAfterSignIn(userId: session.userId)
            if accountChanged {
                await appStore.reconcileVisibleMascotAfterAccountChange(overlayManager: overlayManager)
            } else {
                await appStore.syncAccountLibraryAfterSignIn(overlayManager: overlayManager)
            }
            await resumePendingDesktopAuthorization()
            await synchronizeInstalledRuntimeInventory()
        }
    }

    /// masko-agent://add?link=…: add the mascot at a release link and put it
    /// on the desk, exactly as add_mascot does, then use the link's one-time
    /// claim code if it has one.
    private func addMascotFromLink(_ raw: String) async {
        let link: MascotReleaseLink
        switch MascotReleaseLink.parse(raw) {
        case let .success(parsed): link = parsed
        case let .failure(error):
            showAddLinkFailure(error.localizedDescription)
            return
        }
        switch await MaskoMCPAppHost(store: appStore).addMascot(link, makeActive: true) {
        case .added:
            AnalyticsService.shared.track(.mascotAddedFromLink)
            if let code = MascotReleaseLink.claimCode(in: raw) {
                await AgentInstallToken.claim(code)
            }
        case let .failed(message):
            showAddLinkFailure(message)
        }
    }

    private func showAddLinkFailure(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "This mascot could not be added"
        alert.informativeText = message
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func showAuthCallbackFailure(_ failure: AuthService.AuthCallbackFailure) {
        let message: String
        switch failure {
        case .stateMismatch:
            message = """
            This sign-in link expired or does not match the desktop app. \
            Open the link from masko.ai again, then finish in the new browser tab.
            """
        case .exchangeRejected:
            message = """
            This one-time sign-in link expired or was already used. Start sign-in again from masko.ai.
            """
        case .networkUnavailable:
            message = """
            Masko could not reach masko.ai to finish sign-in. Check your connection and open the link again.
            """
        case .secureStorageUnavailable:
            message = """
            Masko could not securely save this sign-in on your Mac. Check Keychain access and try again.
            """
        case .missingCodeOrState:
            message = """
            The browser did not return a complete sign-in response. Try signing in again.
            """
        case .invalidURL:
            message = """
            Masko received an unexpected sign-in link. Try signing in again.
            """
        }
        notices.show(title: "Could not connect your Masko account", message: message)
        DesktopNoticeFailure.authCallback(failure).report()
    }

    private func confirmAccountSwitch(
        to session: AuthService.PendingSession,
        previousUserId: String
    ) async {
        guard await AuthService.shared.switchAccount(to: session) else {
            notices.show(
                title: "Could not switch accounts",
                message: "Masko could not store the new Desktop account securely on this Mac. Try again."
            )
            DesktopNoticeFailure(operation: .accountSwitch, reason: .keychain).report()
            return
        }
        overlayManager.resetMascotStateForAccountChange()
        AnalyticsService.shared.track(.signedIn, properties: [
            "account_switched": true,
        ])
        AnalyticsService.shared.flush()
        _ = appStore.rebindAccountStorageForAccountSwitch(
            previousUserId: previousUserId,
            newUserId: session.userId
        )
        await appStore.reconcileVisibleMascotAfterAccountChange(overlayManager: overlayManager)
        await resumePendingDesktopAuthorization()
        await synchronizeInstalledRuntimeInventory()
    }

    /// `attempt` counts redemptions of this link after an account change
    /// (`linkInterrupted`). Every stop after the redemption is logged and
    /// either retried or told: a redeemed link is never dropped silently.
    private func handleDesktopAuthorization(_ link: DesktopAuthorizationDeepLink, attempt: Int = 1) async {
        pendingDesktopAuthorization = link
        // A link that launches Masko arrives before startup has validated
        // the session, restored the mascot and installed the overlay
        // runtime. Applied then, it misread what plays and crashed the
        // overlay (`requiredControlContext`), so it waits for startup.
        if !appStore.startupMascotResolved {
            let ready = await LinkedMascotDeskAction.wait(
                until: { [appStore] in appStore.startupMascotResolved },
                timeout: LinkedMascotDeskAction.startupWait
            )
            print("[masko-agent] link waited for startup: \(ready ? "ready" : "timed out")")
        }
        guard let authContext = AuthService.shared.beginProtectedDesktopOperation() else {
            // "Add to Mac" needs the account the mascot belongs to. Sign-in
            // opens in the browser; the link stays pending and finishes when
            // the masko://auth callback signs this Mac in.
            startSignInForPendingLink()
            return
        }
        defer { AuthService.shared.endProtectedDesktopOperation() }

        let client = DesktopAuthorizationClient()
        do {
            let redemption = try await client.redeem(
                code: link.code,
                deviceId: authContext.deviceId,
                apiKey: authContext.credential
            )
            guard AuthService.shared.isCurrent(authContext) else {
                await linkInterrupted(link, attempt: attempt, userId: authContext.userId, stage: "after_redeem")
                return
            }
            let applier = DesktopAuthorizationApplier(appStore: appStore)
            guard let application = await applier.apply(redemption, play: link.play) else {
                pendingDesktopAuthorization = nil
                showDesktopAuthorizationFailure(
                    "Masko could not apply the authorized item on this Mac.",
                    DesktopNoticeFailure(operation: .desktopAuthorization, reason: .applyFailed)
                )
                return
            }
            var playNotStarted: String?
            if let mascotId = application.navigateToMascotId {
                if let reason = await placeLinkedMascotOnDesk(mascotId, play: link.play, authContext: authContext) {
                    playNotStarted = appStore.mascotStore.mascots.first(where: { $0.id == mascotId })?.name ?? "Your mascot"
                    print("[masko-agent] link play not started: \(reason)")
                }
            }

            guard AuthService.shared.isCurrent(authContext) else {
                await linkInterrupted(link, attempt: attempt, userId: authContext.userId, stage: "after_apply")
                return
            }
            // Queue before sending. A valid local install must survive an
            // offline completion receipt and will retry on the next launch.
            let mascotInventory = appStore.mascotStore.installedMascotInventory(
                activeMascotId: appStore.activeMascotId
            )
            guard DesktopAppInstallationReporter.shared.recordAppliedAuthorization(
                authorizationId: redemption.authorization.id,
                mascotInventory: mascotInventory,
                userId: authContext.userId
            ) else {
                showDesktopAuthorizationFailure(
                    "The item was applied, but Masko could not save its completion receipt. Open the link again to finish.",
                    DesktopNoticeFailure(operation: .desktopAuthorization, reason: .receiptFailed)
                )
                return
            }
            await DesktopAppInstallationReporter.shared.flushCurrentAccount()
            pendingDesktopAuthorization = nil
            if let name = playNotStarted {
                notices.show(
                    title: "\(name) is on your Mac",
                    message: "It could not start playing yet. Pick it with Change mascot in the quick actions to put it on your desk."
                )
                DesktopNoticeFailure(operation: .desktopAuthorization, reason: .playNotStarted).report()
            }
        } catch {
            handleDesktopAuthorizationError(error)
        }
    }

    /// Opens masko.ai's sign-in for this Mac in the browser.
    /// Performance: one browser open, only for a link that needs sign-in.
    private func startSignInForPendingLink() {
        let url = AuthService.shared.signInURL(deviceId: DesktopDeviceIdentity.shared.id)
        print("[masko-agent] link waits for sign-in")
        NSWorkspace.shared.open(url)
    }

    /// A redeemed link whose account changed before its completion receipt
    /// (`InterruptedLinkStep`): logged, then redeemed again once while the
    /// same account is signed in, or the person is told. Signed out or on
    /// another account, `pendingDesktopAuthorization` keeps the link for the
    /// next sign-in.
    private func linkInterrupted(
        _ link: DesktopAuthorizationDeepLink,
        attempt: Int,
        userId: String,
        stage: String
    ) async {
        let step = InterruptedLinkStep.decide(
            attempt: attempt,
            isSignedIn: AuthService.shared.isSignedIn,
            sameAccount: AuthService.shared.userId == userId
        )
        print("[masko-agent] link interrupted \(stage): sign-in changed, attempt \(attempt), \(step)")
        let failure = DesktopNoticeFailure(operation: .desktopAuthorization, reason: .signInChanged)
        switch step {
        case .retry:
            await handleDesktopAuthorization(link, attempt: attempt + 1)
        case .waitForSignIn:
            showDesktopAuthorizationFailure(
                "The Masko account changed before this was added. Sign in with the account you use on masko.ai, and Masko will finish.",
                failure
            )
        case .giveUp:
            pendingDesktopAuthorization = nil
            showDesktopAuthorizationFailure(
                "Masko could not finish adding this. Return to masko.ai and open it again.",
                failure
            )
        }
    }

    /// What a link install does with the desk (`LinkedMascotDeskAction`).
    /// A plain link puts the mascot on screen only when no mascot is active
    /// yet, so an existing choice is never replaced. A `play=1` link (the
    /// Studio's "Add to Mac") replaces what plays, or starts the new version
    /// of the mascot already there, once its first loop is ready so it never
    /// shows blank. When that loop cannot load within
    /// `LinkedMascotDeskAction.firstLoopWait`, the desk stays as it is and
    /// the closed reason comes back so the person is told. Nil otherwise.
    /// Performance: at most one first-loop download, only for `play=1`.
    private func placeLinkedMascotOnDesk(
        _ mascotId: UUID,
        play: Bool,
        authContext: AuthService.AuthenticatedDesktopContext
    ) async -> String? {
        let action = LinkedMascotDeskAction.decide(
            play: play,
            isOverlayEnabled: overlayManager.isOverlayEnabled,
            hasActiveMascot: appStore.activeMascotId != nil
        )
        // Startup did not finish within its wait: the overlay runtime may
        // not exist yet, so the desk is not touched.
        if action != .leave, !appStore.startupMascotResolved {
            print("[masko-agent] link left the desk: startup not ready")
            return play ? "startup_not_ready" : nil
        }
        switch action {
        case .leave:
            return nil
        case .show:
            guard let mascot = appStore.mascotStore.mascots.first(where: { $0.id == mascotId }) else { return nil }
            appStore.setActiveMascotId(mascot.id)
            overlayManager.showOverlayWithConfig(mascot.config, reason: "link_install")
            return nil
        case .play:
            guard let config = appStore.mascotStore.mascots.first(where: { $0.id == mascotId })?.config else {
                return "mascot_missing"
            }
            let firstLoop = await LinkedMascotDeskAction.firstLoop(within: LinkedMascotDeskAction.firstLoopWait) {
                await VideoCache.shared.preloadInitialLoop(in: config)
            }
            guard let firstLoop else { return "first_loop_timed_out" }
            guard firstLoop == .cached || firstLoop == .downloaded else { return "first_loop_\(firstLoop)" }
            // The caller tells an account change apart from a failed play.
            guard AuthService.shared.isCurrent(authContext) else { return nil }
            appStore.useMascot(mascotId, overlayManager: overlayManager, reason: "link_play")
            return nil
        }
    }

    private func resumePendingDesktopAuthorization() async {
        guard let link = pendingDesktopAuthorization,
              AuthService.shared.isSignedIn else {
            return
        }
        await handleDesktopAuthorization(link)
    }

    private func handleDesktopAuthorizationError(_ error: Error) {
        if case let DesktopAuthorizationClientError.server(_, code, message) = error {
            let failure = DesktopNoticeFailure.desktopAuthorization(serverCode: code)
            switch code {
            case "account_mismatch":
                // The link stays pending: signing in with the account it
                // belongs to finishes it.
                showDesktopAuthorizationFailure(
                    "This link belongs to another Masko account. Sign in with that account in the browser that opens, and Masko will finish.",
                    failure
                )
                startSignInForPendingLink()
                return
            case "authorization_expired", "authorization_not_found":
                pendingDesktopAuthorization = nil
                showDesktopAuthorizationFailure(
                    "This link expired. Return to masko.ai and open it again.",
                    failure
                )
                return
            case "authorization_completed":
                pendingDesktopAuthorization = nil
                showDesktopAuthorizationFailure("This link was already completed.", failure)
                return
            default:
                pendingDesktopAuthorization = nil
                showDesktopAuthorizationFailure(message ?? "Masko could not verify this link.", failure)
                return
            }
        }

        showDesktopAuthorizationFailure(
            "Masko could not reach masko.ai. Check your connection and try again.",
            DesktopNoticeFailure(operation: .desktopAuthorization, reason: .network)
        )
    }

    private func shouldHandleMaskoURL(_ url: URL) -> Bool {
        let now = Date()
        let cutoff = now.addingTimeInterval(-2)
        recentMaskoURLFingerprints = recentMaskoURLFingerprints.filter {
            $0.value >= cutoff
        }
        let fingerprint = SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        guard recentMaskoURLFingerprints[fingerprint] == nil else { return false }
        recentMaskoURLFingerprints[fingerprint] = now
        return true
    }

    private func showDesktopAuthorizationFailure(_ message: String, _ failure: DesktopNoticeFailure) {
        failure.report()
        notices.show(title: "Could not open this item", message: message)
    }

    func synchronizeInstalledRuntimeInventory() async {
        guard let userId = AuthService.shared.userId else { return }
        DesktopAppInstallationReporter.shared.replaceMascotInventory(
            appStore.mascotStore.installedMascotInventory(
                activeMascotId: appStore.activeMascotId
            ),
            userId: userId
        )
        await DesktopAppInstallationReporter.shared.flushCurrentAccount()
    }

    /// Connect the SwiftUI app shell's overlay manager to AppStore's Control
    /// ports and overlay-facing dependencies.
    ///
    /// Performance: one-time launch wiring only; no timers, I/O, or per-event
    /// work.
    static func installOverlayComposition(appStore: AppStore, overlayManager: OverlayManager) {
        overlayManager.installControlContext(
            OverlayControlContext(
                controlSessionSurface: appStore.controlSessionSurface,
                controlInteractionSurface: appStore.controlInteractionSurface,
                mascotSpeechSurface: appStore.mascotSpeechSurface,
                agentStatsChannel: appStore.agentStatsChannel,
                controlFocusSurface: appStore.controlFocusSurface,
                hotkeyManager: appStore.hotkeyManager,
                sessionSwitcherStore: appStore.sessionSwitcherStore,
                appMenuStore: appStore.appMenuStore,
                overlayStore: appStore.overlayStore,
                surfaceDecisionStore: appStore.surfaceDecisionStore,
                surfaceRehostingStore: appStore.surfaceRehostingStore,
                mascotInputBus: appStore.bus,
                interactionObserver: appStore.environmentMonitor.interaction
            )
        )

        appStore.overlayManager = overlayManager
        appStore.mascotOverlayRuntimeSurface = overlayManager.mascotOverlayRuntimeSurface
        appStore.mascotOverlayPlacementSurface = overlayManager.mascotOverlayPlacementSurface
        appStore.overlayPresentationSurface = overlayManager.overlayPresentationSurface
        appStore.surfaceCoordinator.connectHost(
            participants: { [weak overlayManager] in overlayManager?.currentSurfaceParticipants ?? [] },
            applyDecisions: { [weak overlayManager] decisions in overlayManager?.applySurfaceDecisions(decisions) }
        )
        appStore.surfaceParticipantsDidChange(reason: "overlay_composition_installed")
        overlayManager.onMascotPlacementChangedForMaskoApps = { [weak appStore] in
            appStore?.surfaceParticipantsDidChange(reason: "mascot_placement_changed")
        }
        overlayManager.persistentMascotAnalyticsIdentity = { [weak appStore] config in
            appStore?.persistentMascotAnalyticsIdentity(for: config)
        }
        overlayManager.onDirectorInput = { [weak appStore] name, value, speed in
            appStore?.publishAgentInput(name, value: value, speed: speed)
        }
        overlayManager.onPersistentMascotRuntimeCommitted = { [weak appStore] config in
            appStore?.persistentMascotRuntimeDidCommit(config)
        }
        overlayManager.onMascotReactionsFinished = { [weak appStore] requestIds in
            appStore?.mascotReactionsFinished(requestIds: requestIds)
        }
        overlayManager.onMascotReleaseAvailable = { [weak appStore, weak overlayManager] in
            guard let appStore, let overlayManager else { return }
            Task { @MainActor in
                await appStore.refreshMascotUpdates(overlayManager: overlayManager)
            }
        }
        overlayManager.onSurfaceParticipationChanged = { [weak appStore] in
            appStore?.surfaceParticipantsDidChange(reason: "surface_participants_changed")
        }
        appStore.overlayStore.onHostPresentationChanged = { [weak appStore] in
            appStore?.surfaceParticipantsDidChange(reason: "host_presentation_changed")
        }
    }
}

/// A notice that reports a failure, sent to `desktop_operational_error`
/// when it shows. Closed keys only: never the notice's text, a URL or an
/// account.
struct DesktopNoticeFailure: LocalizedError, Equatable {
    enum Operation: String {
        case authCallback = "auth_callback"
        case accountSave = "account_save"
        case accountSwitch = "account_switch"
        case desktopAuthorization = "desktop_authorization"
    }

    enum Reason: String {
        case stateMismatch = "state_mismatch"
        case exchangeRejected = "exchange_rejected"
        case network, keychain
        case missingCode = "missing_code"
        case invalidURL = "invalid_url"
        case accountMismatch = "account_mismatch"
        case expired, completed
        /// The authorized item could not be applied on this Mac.
        case applyFailed = "apply_failed"
        /// The item was applied but its completion receipt was not saved.
        case receiptFailed = "receipt_failed"
        /// The account changed after the link was redeemed, before its
        /// receipt; the person is told (`InterruptedLinkStep`).
        case signInChanged = "sign_in_changed"
        /// "Add to Mac" installed the mascot, but its first loop was not
        /// ready in time to put it on the desk.
        case playNotStarted = "play_not_started"
    }

    let operation: Operation
    let reason: Reason

    var errorDescription: String? { "\(operation.rawValue): \(reason.rawValue)" }

    var properties: [String: Any] { ["reason": reason.rawValue] }

    static func authCallback(_ failure: AuthService.AuthCallbackFailure) -> DesktopNoticeFailure {
        let reason: Reason = switch failure {
        case .stateMismatch: .stateMismatch
        case .exchangeRejected: .exchangeRejected
        case .networkUnavailable: .network
        case .secureStorageUnavailable: .keychain
        case .missingCodeOrState: .missingCode
        case .invalidURL: .invalidURL
        }
        return DesktopNoticeFailure(operation: .authCallback, reason: reason)
    }

    /// A redemption the server refused, by its error code. Another code, or
    /// none, is a rejected exchange.
    static func desktopAuthorization(serverCode: String?) -> DesktopNoticeFailure {
        let reason: Reason = switch serverCode {
        case "account_mismatch": .accountMismatch
        case "authorization_expired", "authorization_not_found": .expired
        case "authorization_completed": .completed
        default: .exchangeRejected
        }
        return DesktopNoticeFailure(operation: .desktopAuthorization, reason: reason)
    }

    func report() {
        AnalyticsService.shared.captureOperationalError(self, operation: operation.rawValue, properties: properties)
    }
}
