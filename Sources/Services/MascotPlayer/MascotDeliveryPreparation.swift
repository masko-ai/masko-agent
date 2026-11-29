import Foundation

/// A config's release delivery before its media are on this Mac: the
/// delivery Masko sent for it (`MascotDeliveryLibrary`), or one built from
/// the config when the Mac has none yet (an install from before deliveries
/// were kept, a dev install, an offline first launch after the update).
struct MascotPlayableDelivery {
    /// The saved config, upgraded.
    let config: MaskoAnimationConfig
    /// The delivery, renamed.
    let document: MascotDeliveryDocument
    let source: MascotDeliverySource?
    let mascotKey: String

    @MainActor
    static func resolve(
        _ config: MaskoAnimationConfig,
        library: MascotDeliveryLibrary = .shared
    ) -> MascotPlayableDelivery {
        let upgraded = MascotConfigUpgrader.upgrade(config)
        if let record = library.record(for: upgraded),
           var document = MascotDeliveryDocument(data: record.delivery) {
            document.applyMacUpgrades()
            return MascotPlayableDelivery(
                config: upgraded,
                document: document,
                source: record.source,
                mascotKey: record.source?.mascotKey ?? "config:\(upgraded.name)"
            )
        }
        var document = MascotDeliveryDocument.wrapping(upgraded)
        document.applyMacUpgrades()
        return MascotPlayableDelivery(
            config: upgraded,
            document: document,
            source: nil,
            mascotKey: "config:\(upgraded.name)"
        )
    }

    /// The release for the player, every link pointed at the cache whether
    /// the file is there yet or not (a missing file fails at once instead of
    /// the player downloading it in the middle of a session), and every
    /// cached clip timed as the Mac has always played it.
    func prepared(
        document: MascotDeliveryDocument? = nil,
        timings: [String: MascotClipTiming] = [:],
        cache: VideoCache = .shared
    ) -> MascotPreparedDelivery {
        let document = document ?? self.document
        let media = document.mediaFiles
        return MascotPreparedDelivery(
            config: config,
            document: document,
            localized: MascotPreparedDelivery.localized(document, timings: timings, cache: cache),
            source: source,
            mascotKey: mascotKey,
            media: media,
            missing: cache.missingMascotMedia(media),
            timings: timings
        )
    }
}

extension MascotPreparedDelivery {
    /// What the player gets from a renamed delivery: local links and clip
    /// timings. Every delivery one player gets (the first, a link refresh, a
    /// same-release check) goes through here with the same timings, so the
    /// player always sees the same graph.
    static func localized(
        _ document: MascotDeliveryDocument,
        timings: [String: MascotClipTiming],
        cache: VideoCache = .shared
    ) -> Data {
        var copy = document
        copy.applyClipTimings(timings)
        copy.localize { link, _ in cache.localFile(for: link) }
        return copy.data
    }
}

/// Downloads a whole mascot (every clip, still picture and sound) before it
/// first appears, so the player only ever gets local files and never waits
/// for a download mid-session. Expired signed links are renewed once with a
/// fresh delivery of the same release.
@MainActor
enum MascotDeliveryPreparer {
    static func prepare(
        _ playable: MascotPlayableDelivery,
        priority: VideoDownloadPriority,
        progress: @escaping @Sendable (Double) -> Void
    ) async -> MascotPreparedDelivery {
        let cache = VideoCache.shared
        var document = playable.document
        let outcome = await cache.downloadMascotMedia(document.mediaFiles, priority: priority, progress: progress)
        if !outcome.expired.isEmpty, let source = playable.source {
            switch try? await source.fetchFreshDelivery() {
            case .delivery(let data)?:
                if var fresh = MascotDeliveryDocument(data: data) {
                    fresh.applyMacUpgrades()
                    if fresh.shape == document.shape {
                        MascotDeliveryLibrary.shared.save(delivery: data, for: playable.config, source: source)
                        document = fresh
                        let expiredKeys = Set(outcome.expired.map { VideoCache.cacheKey(for: $0.url) })
                        let renewed = fresh.mediaFiles.filter {
                            expiredKeys.contains(VideoCache.cacheKey(for: $0.url))
                        }
                        _ = await cache.downloadMascotMedia(renewed, priority: priority)
                    }
                }
            case .unavailable?:
                if case let .marketplace(slug, _) = source {
                    print("[masko-agent] VideoCache: access revoked for \(slug) (reason=player-refresh)")
                }
            case nil:
                break
            }
        }
        let timings = await MascotClipLengths.shared.timings(for: document, cache: cache)
        let prepared = playable.prepared(document: document, timings: timings, cache: cache)
        if !prepared.missing.isEmpty {
            print(
                "[masko-agent] player: \(prepared.missing.count) of \(prepared.media.count) files"
                    + " of \(playable.config.name) could not be fetched yet"
            )
        }
        return prepared
    }
}
