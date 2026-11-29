import Foundation

/// Where a stored delivery can be fetched again: the routes that installed
/// the mascot. A fresh fetch renews signed links and finds new releases.
enum MascotDeliverySource: Equatable, Sendable {
    case marketplace(slug: String, listingId: String?)
    case owner(resourceId: String)
    /// A public release of a canvas: no account, permanent public links.
    case publicRelease(canvasId: String)
    /// A canvas read from its private app link (key inside the link):
    /// signed links, renewed by fetching the same link again.
    case appLink(canvasId: String, link: String)

    /// The installed mascot this delivery belongs to, the same for every
    /// release of it.
    var mascotKey: String {
        switch self {
        case let .marketplace(slug, listingId):
            return "marketplace:\(listingId ?? slug)"
        case let .owner(resourceId):
            return "owner:\(resourceId)"
        case let .publicRelease(canvasId), let .appLink(canvasId, _):
            // The same saved mascot whichever link installed it.
            return "public:\(canvasId)"
        }
    }

    init?(_ mascot: SavedMascot) {
        if mascot.isPublicReleaseMascot, let canvasId = mascot.publicCanvasId {
            if let link = mascot.appDeliveryLink, !link.isEmpty {
                self = .appLink(canvasId: canvasId, link: link)
            } else {
                self = .publicRelease(canvasId: canvasId)
            }
        } else if mascot.isOwnerMascot, let resourceId = mascot.resourceId {
            self = .owner(resourceId: resourceId)
        } else if mascot.isMarketplaceMascot, let slug = mascot.templateSlug {
            self = .marketplace(slug: slug, listingId: mascot.listingId)
        } else {
            return nil
        }
    }

    fileprivate var record: [String: Any] {
        switch self {
        case let .marketplace(slug, listingId):
            var record: [String: Any] = ["kind": "marketplace", "slug": slug]
            record["listingId"] = listingId
            return record
        case let .owner(resourceId):
            return ["kind": "owner", "resourceId": resourceId]
        case let .publicRelease(canvasId):
            return ["kind": "public", "canvasId": canvasId]
        case let .appLink(canvasId, link):
            return ["kind": "app", "canvasId": canvasId, "link": link]
        }
    }

    fileprivate init?(record: Any?) {
        guard let record = record as? [String: Any] else { return nil }
        switch record["kind"] as? String {
        case "marketplace":
            guard let slug = record["slug"] as? String else { return nil }
            self = .marketplace(slug: slug, listingId: record["listingId"] as? String)
        case "owner":
            guard let resourceId = record["resourceId"] as? String else { return nil }
            self = .owner(resourceId: resourceId)
        case "public":
            guard let canvasId = record["canvasId"] as? String else { return nil }
            self = .publicRelease(canvasId: canvasId)
        case "app":
            guard let canvasId = record["canvasId"] as? String,
                  let link = record["link"] as? String else { return nil }
            self = .appLink(canvasId: canvasId, link: link)
        default:
            return nil
        }
    }

    enum FreshDelivery {
        case delivery(Data)
        /// The account no longer owns the mascot, or it is gone.
        case unavailable
    }

    /// Fetches the mascot's current delivery from Masko, as installed.
    func fetchFreshDelivery() async throws -> FreshDelivery {
        switch self {
        case let .marketplace(slug, listingId):
            switch await MascotStore.fetchMarketplaceConfigOutcome(slug: slug, listingId: listingId) {
            case .success(let response):
                guard let data = response.delivery?.deliveryJSON else {
                    throw MascotDeliveryFetchError.noDelivery
                }
                return .delivery(data)
            case .revoked, .notFound, .listingReplaced:
                return .unavailable
            case .transport(let error):
                throw error
            default:
                throw MascotDeliveryFetchError.unavailable
            }
        case let .owner(resourceId):
            switch await MascotStore.fetchOwnerMascotConfig(mascotId: resourceId) {
            case .success(let response):
                guard let data = response.delivery?.deliveryJSON else {
                    throw MascotDeliveryFetchError.noDelivery
                }
                return .delivery(data)
            case .notFound:
                return .unavailable
            case .transport(let error):
                throw error
            case .other:
                throw MascotDeliveryFetchError.unavailable
            }
        case let .publicRelease(canvasId):
            // Public links never expire, so this only runs when the player
            // or a missing file asks again; it reads the current release,
            // and the player keeps its own when the shape changed.
            switch await PublicCanvasReleaseClient.fetchPlayerDelivery(canvasId: canvasId) {
            case .success(let data):
                return .delivery(data)
            case .notFound:
                return .unavailable
            case .failure(.transport(let error)):
                throw error
            case .failure:
                throw MascotDeliveryFetchError.unavailable
            }
        case let .appLink(_, link):
            // Signed links expire: the player or a missing file asks again,
            // and the same link answers with fresh signatures.
            guard let url = URL(string: link) else { throw MascotDeliveryFetchError.unavailable }
            switch await PublicCanvasReleaseClient.fetchPlayerDelivery(appLink: url) {
            case .success(let data):
                return .delivery(data)
            case .notFound:
                return .unavailable
            case .failure(.transport(let error)):
                throw error
            case .failure:
                throw MascotDeliveryFetchError.unavailable
            }
        }
    }
}

enum MascotDeliveryFetchError: Error {
    case noDelivery
    case unavailable
}

/// The release deliveries of installed mascots, as Masko sent them, so the
/// player gets every field the saved config drops (clip voices, speed
/// inputs, `release.id`). One file per graph in
/// `masko-agent/mascot-deliveries/<fingerprint>.json`, shared by every
/// account on this Mac: `mascots.json` stays the shape older builds read,
/// and the overlay finds a config's delivery without knowing which saved
/// mascot it came from.
///
/// Performance: one 50 to 300 KB file written per install, update or link
/// refresh, and read once per mascot launch on the main actor.
final class MascotDeliveryLibrary: Sendable {
    static let shared = MascotDeliveryLibrary()

    struct Record {
        let delivery: Data
        let source: MascotDeliverySource?
    }

    private let folder: URL

    init(folder: URL = LocalStorage.appSupportDir.appendingPathComponent("mascot-deliveries", isDirectory: true)) {
        self.folder = folder
    }

    /// Keeps a delivery Masko sent for an installed mascot. `config` is the
    /// config the Mac saved from it, which names the file.
    func save(delivery: Data, for config: MaskoAnimationConfig, source: MascotDeliverySource?) {
        guard let fingerprint = MascotDeliveryFingerprint.of(config),
              let object = try? JSONSerialization.jsonObject(with: delivery) else { return }
        var record: [String: Any] = [
            "recordVersion": 1,
            "savedAt": ISO8601DateFormatter().string(from: Date()),
            "delivery": object
        ]
        record["source"] = source?.record
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: record, options: [.withoutEscapingSlashes])
            try data.write(to: file(for: fingerprint), options: .atomic)
        } catch {
            print("[masko-agent] mascot delivery not saved: \(error.localizedDescription)")
        }
    }

    func hasDelivery(for config: MaskoAnimationConfig) -> Bool {
        guard let fingerprint = MascotDeliveryFingerprint.of(config) else { return false }
        return FileManager.default.fileExists(atPath: file(for: fingerprint).path)
    }

    func record(for config: MaskoAnimationConfig) -> Record? {
        guard let fingerprint = MascotDeliveryFingerprint.of(config) else { return nil }
        return record(fingerprint: fingerprint)
    }

    func record(fingerprint: String) -> Record? {
        guard let data = try? Data(contentsOf: file(for: fingerprint)),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let delivery = root["delivery"],
              let deliveryData = try? JSONSerialization.data(withJSONObject: delivery, options: [.withoutEscapingSlashes]) else {
            return nil
        }
        return Record(delivery: deliveryData, source: MascotDeliverySource(record: root["source"]))
    }

    /// Deletes deliveries no config on this Mac has used for `interval`
    /// (30 days). A mascot of another account that comes back fetches its
    /// delivery again at the next update check.
    func evictStale(keeping fingerprints: Set<String>, olderThan interval: TimeInterval = 30 * 24 * 60 * 60) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-interval)
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return
        }
        for file in files where !fingerprints.contains(file.deletingPathExtension().lastPathComponent) {
            if let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               modified < cutoff {
                try? fm.removeItem(at: file)
            }
        }
    }

    /// Cache keys of every file the saved deliveries play, AV1 clips
    /// included: `mascots.json` keeps only the HEVC files of the older config,
    /// so the cache would otherwise delete the player's AV1 clips.
    func mediaCacheKeys() -> Set<String> {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var keys = Set<String>()
        for file in files where file.pathExtension == "json" {
            guard let record = record(fingerprint: file.deletingPathExtension().lastPathComponent),
                  let document = MascotDeliveryDocument(data: record.delivery) else { continue }
            keys.formUnion(document.mediaFiles.map { VideoCache.cacheKey(for: $0.url) })
        }
        return keys
    }

    private func file(for fingerprint: String) -> URL {
        folder.appendingPathComponent("\(fingerprint).json")
    }
}
