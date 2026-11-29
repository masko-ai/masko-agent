import Foundation

@MainActor
final class MascotOverlayActivationEffectsCoordinator {
    typealias AnalyticsEffect = (AnalyticsEvent, [String: Any]) -> Void
    typealias VisibleMascotEffect = (MascotAnalyticsIdentity?) -> Void
    typealias PersistentMascotIdentityProvider = (MaskoAnimationConfig) -> MascotAnalyticsIdentity?
    typealias PreloadEffect = (MaskoAnimationConfig) async -> Void
    typealias PersistConfigEffect = (Data) -> Void

    private let track: AnalyticsEffect
    private let setVisibleMascot: VisibleMascotEffect
    private let persistentMascotIdentity: PersistentMascotIdentityProvider
    private let preload: PreloadEffect
    private let persistConfig: PersistConfigEffect
    private var lastPersistentMascotIdentity: MascotAnalyticsIdentity?
    private var preloadTask: Task<Void, Never>?

    init(
        track: @escaping AnalyticsEffect = { event, properties in
            AnalyticsService.shared.track(event, properties: properties)
        },
        setVisibleMascot: @escaping VisibleMascotEffect = { identity in
            AnalyticsService.shared.setVisibleMascot(identity)
        },
        persistentMascotIdentity: @escaping PersistentMascotIdentityProvider = { _ in nil },
        preload: @escaping PreloadEffect = { config in
            await VideoCache.shared.preload(config: config)
        },
        persistConfig: @escaping PersistConfigEffect = { data in
            MascotOverlayPreferences().overlayConfigData = data
        }
    ) {
        self.track = track
        self.setVisibleMascot = setVisibleMascot
        self.persistentMascotIdentity = persistentMascotIdentity
        self.preload = preload
        self.persistConfig = persistConfig
    }

    func runtimeDidCommit(config: MaskoAnimationConfig) {
        let identity = persistentMascotIdentity(config) ??
            MascotAnalyticsIdentity(name: config.name)
        setVisibleMascot(identity)
        let changedMascot = lastPersistentMascotIdentity.map { $0 != identity } ?? false
        lastPersistentMascotIdentity = identity
        track(
            changedMascot ? .mascotChanged : .mascotActivated,
            ["mascot_name": identity.name]
        )
    }

    func runtimeDidTeardown() {
        preloadTask?.cancel()
        preloadTask = nil
        setVisibleMascot(nil)
    }

    func preloadVideos(for config: MaskoAnimationConfig) {
        preloadTask?.cancel()
        let preload = self.preload
        preloadTask = Task {
            await preload(config)
        }
    }

    func persistConfig(_ data: Data) {
        persistConfig(data)
    }
}
