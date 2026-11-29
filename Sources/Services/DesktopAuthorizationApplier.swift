import Foundation

struct DesktopAuthorizationApplicationResult {
    let navigateToMascotId: UUID?
}

/// What a redeemed link does with the desk once its mascot is installed.
/// Pure, so the rule table is tested:
///
/// | play | Mascot on | Something active | Result |
/// |------|-----------|------------------|--------|
/// | no   | yes       | no               | show   |
/// | no   | yes       | yes (any)        | leave  |
/// | no   | no        | any              | leave  |
/// | yes  | any       | any              | play   |
///
/// With `play`, the linked mascot being the one already on the desk changes
/// nothing: playing it starts the version the link just installed.
enum LinkedMascotDeskAction: Equatable {
    /// The desk stays as it is.
    case leave
    /// Nothing plays yet: show the mascot now, the way a link always has.
    case show
    /// `play=1`: once its first loop is ready, the mascot turns on, replaces
    /// whatever plays, or starts its new version when it is already there.
    case play

    static func decide(
        play: Bool,
        isOverlayEnabled: Bool,
        hasActiveMascot: Bool
    ) -> LinkedMascotDeskAction {
        if play { return .play }
        return isOverlayEnabled && !hasActiveMascot ? .show : .leave
    }

    /// How long a link that launches Masko waits for startup to resolve the
    /// mascot (`AppStore.startupMascotResolved`): launch validates the
    /// session (up to 15 s) and syncs the library first.
    static let startupWait: Duration = .seconds(30)

    /// Waits until `isReady` holds, checking every `interval`, for at most
    /// `timeout`. True once it holds.
    /// Performance: ten checks a second, only while a link waits at launch.
    @MainActor
    static func wait(
        until isReady: () -> Bool,
        timeout: Duration,
        interval: Duration = .milliseconds(100)
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !isReady() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: interval)
        }
        return true
    }

    /// How long `play` waits for the first loop. Past it the desk stays as
    /// it is, so a slow download (one queued behind launch warmup, say)
    /// never holds back the link's completion receipt.
    static let firstLoopWait: Duration = .seconds(20)

    /// The first loop's preload, or nil when it takes longer than `timeout`.
    /// The preload is not cancelled: it keeps filling the cache.
    /// Performance: one timer task per `play` link.
    static func firstLoop(
        within timeout: Duration,
        _ preload: @escaping @Sendable () async -> VideoCache.InitialLoopPreloadResult
    ) async -> VideoCache.InitialLoopPreloadResult? {
        let results = AsyncStream<VideoCache.InitialLoopPreloadResult?> { continuation in
            Task {
                continuation.yield(await preload())
                continuation.finish()
            }
            let timer = Task {
                try? await Task.sleep(for: timeout)
                continuation.yield(nil)
                continuation.finish()
            }
            continuation.onTermination = { _ in timer.cancel() }
        }
        for await result in results {
            return result
        }
        return nil
    }
}

/// What the link handler does when the signed-in account stopped matching
/// the one that redeemed the link before its completion receipt was saved:
/// signed out, switched, or its credential replaced meanwhile. Never
/// silent. Pure, so the rule is tested.
enum InterruptedLinkStep: Equatable {
    /// The same account is signed in: redeem the link again, once. A
    /// redeemed link redeems again until it is completed or expires.
    case retry
    /// Signed out, or another account: the link waits for the next sign-in
    /// and the person is told.
    case waitForSignIn
    /// The retry was interrupted too: the person is told to open it again.
    case giveUp

    static func decide(attempt: Int, isSignedIn: Bool, sameAccount: Bool) -> InterruptedLinkStep {
        guard isSignedIn, sameAccount else { return .waitForSignIn }
        return attempt < 2 ? .retry : .giveUp
    }
}

/// Applies a redeemed Desktop authorization to local runtime state. Network
/// authentication and UI error presentation stay outside this owner.
@MainActor
struct DesktopAuthorizationApplier {
    private let appStore: AppStore

    init(appStore: AppStore) {
        self.appStore = appStore
    }

    /// `play` is the link's `play` flag, sent with `desktop_mascot_installed`.
    func apply(
        _ redemption: DesktopAuthorizationRedemption,
        play: Bool
    ) async -> DesktopAuthorizationApplicationResult? {
        let analyticsProperties: [String: Any] = ["play": play]
        switch redemption.delivery.kind {
        case .marketplaceMascot:
            return await applyMarketplaceMascot(redemption, analyticsProperties: analyticsProperties)
        case .mascot:
            return applyOwnerMascot(redemption, analyticsProperties: analyticsProperties)
        }
    }

    private func applyMarketplaceMascot(
        _ redemption: DesktopAuthorizationRedemption,
        analyticsProperties: [String: Any]
    ) async -> DesktopAuthorizationApplicationResult? {
        guard redemption.authorization.resourceKind == .marketplaceMascot,
              redemption.authorization.action == .install,
              let config = redemption.delivery.marketplaceConfig,
              await appStore.mascotStore.installMarketplaceAuthorization(
                config,
                analyticsProperties: analyticsProperties
              ) else {
            return nil
        }
        let mascotId = appStore.mascotStore.mascotInstalledFromListing(
            slug: config.slug,
            listingId: config.listingId
        )?.id
        return DesktopAuthorizationApplicationResult(navigateToMascotId: mascotId)
    }

    private func applyOwnerMascot(
        _ redemption: DesktopAuthorizationRedemption,
        analyticsProperties: [String: Any]
    ) -> DesktopAuthorizationApplicationResult? {
        guard redemption.authorization.resourceKind == .mascot,
              [.install, .update].contains(redemption.authorization.action),
              let config = redemption.delivery.mascotConfig,
              config.resourceId == redemption.authorization.resourceId,
              String(config.resourceVersionNumber) == redemption.authorization.resourceVersion,
              config.runtimeContentHash == redemption.authorization.contentHash,
              let update = appStore.mascotStore.installOwnerMascotAuthorization(
                config,
                analyticsProperties: analyticsProperties
              ) else {
            return nil
        }
        return DesktopAuthorizationApplicationResult(navigateToMascotId: update.mascotId)
    }
}
