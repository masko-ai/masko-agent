import Foundation

enum SavedMascotResourceKind: String, Codable {
    case marketplaceListing = "marketplace_listing"
    case mascot
}

struct SavedMascot: Identifiable, Codable {
    let id: UUID
    var name: String
    var config: MaskoAnimationConfig
    let addedAt: Date
    var templateSlug: String?
    /// Marketplace listing id if this mascot was installed from the marketplace.
    /// Nil for debug-only dev canvas installs.
    var listingId: String?
    /// Last marketplace mascot version the desktop downloaded.
    var mascotVersion: Int?
    /// Content hash of the marketplace release at download time. Logged with analytics.
    var marketplaceReleaseContentHash: String?
    /// Marketplace listing's preview video URL (e.g. the idle loop). Kept in
    /// mascots.json for older builds and reported by the Connection Doctor.
    var previewVideoUrl: String?
    /// Delivery URL metadata. Signed URL expiry does not expire the mascot;
    /// cached local files can keep playing after this date.
    var deliveryAccess: MascotDeliveryAccess? = nil
    /// Neutral identity for the installed runtime. Legacy marketplace fields
    /// remain encoded so older Desktop builds can still read the same file.
    var resourceKind: SavedMascotResourceKind? = nil
    var resourceId: String? = nil
    var resourceVersionNumber: Int? = nil
    var runtimeBuildId: String? = nil
    var runtimeContentHash: String? = nil
    var sourceListingId: String? = nil
    /// When this Mac last installed a new version of this mascot: the first
    /// add, then each owner or marketplace update that replaced its version.
    /// Nil in files written before this field.
    var versionInstalledAt: Date? = nil
    /// The canvas whose public release this mascot plays, for a mascot
    /// installed from a public link. A public mascot has no
    /// `resourceKind`: a new raw value there would make an older build fail
    /// to decode the whole `mascots.json`, while these optional fields are
    /// skipped by older decoders.
    var publicCanvasId: String? = nil
    /// The installed public release (`release_id`), which the update check
    /// compares with the canvas's current one.
    var publicReleaseId: String? = nil
    /// The release's number on its canvas (1, 2, ...), for logs and analytics.
    var publicReleaseNumber: Int? = nil
    /// The private app link (`…/v1/canvases/{id}/delivery?key=masko_app_…`)
    /// for a canvas added from one, else nil. Its file links are signed,
    /// so updates and link refreshes fetch this link again. Kept in
    /// `mascots.json`, which only this user can read, like the rest of the
    /// library; an app key only reads its own mascot's released canvases.
    var appDeliveryLink: String? = nil
}

extension SavedMascot {
    /// Installed from a public link. Never sent to the marketplace or owner
    /// routes, whatever other fields it carries.
    var isPublicReleaseMascot: Bool {
        publicCanvasId?.isEmpty == false
    }

    var isMarketplaceMascot: Bool {
        if isPublicReleaseMascot { return false }
        if let resourceKind {
            return resourceKind == .marketplaceListing
        }
        return listingId?.isEmpty == false
    }

    var isOwnerMascot: Bool {
        !isPublicReleaseMascot && resourceKind == .mascot && resourceId?.isEmpty == false
    }

    var isDevMascot: Bool {
        templateSlug?.hasPrefix(MascotStore.devSlugPrefix) == true
    }

    /// Where the mascot came from, for logs and the runtime snapshot.
    var origin: String {
        if isPublicReleaseMascot { return "public_release" }
        if isMarketplaceMascot { return "marketplace" }
        if isOwnerMascot { return "owner" }
        if isDevMascot { return "dev" }
        return "local"
    }

    /// Compatibility for snapshots created before mascot edits submitted to
    /// Core. New edits never create these rows.
    var isLegacyLocalEditMascot: Bool {
        guard let templateSlug else { return false }
        return templateSlug.hasPrefix(MascotStore.localEditSlugPrefix)
            || templateSlug.hasPrefix(MascotStore.legacyLocalWorkspaceSlugPrefix)
    }

    var isAllowedLibraryMascot: Bool {
        if isMarketplaceMascot || isOwnerMascot || isPublicReleaseMascot || isLegacyLocalEditMascot {
            return true
        }
        #if DEBUG
        return isDevMascot
        #else
        return false
        #endif
    }
}

struct MascotDeliveryAccess: Codable, Equatable {
    let urlMode: String
    let signedUrlExpiresAt: String?
    let lastFetchedAt: String

    enum CodingKeys: String, CodingKey {
        case urlMode
        case signedUrlExpiresAt
        case lastFetchedAt
    }
}

extension MascotDeliveryAccess {
    /// Signed delivery URLs are a renewable lease, independent of the mascot
    /// release version. Refresh ahead of expiry so a 30-minute marketplace
    /// poll cannot leave the active mascot with an expired remote URL.
    func needsCredentialRefresh(
        at now: Date = Date(),
        safetyWindow: TimeInterval = 60 * 60
    ) -> Bool {
        guard urlMode == "signed" else { return false }
        guard let signedUrlExpiresAt,
              let expiresAt = Self.parseISO8601(signedUrlExpiresAt) else {
            return true
        }
        return expiresAt <= now.addingTimeInterval(safetyWindow)
    }

    private static func parseISO8601(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) {
            return date
        }
        return ISO8601DateFormatter().date(from: value)
    }
}

struct MascotDeliveryResponse: Decodable {
    let deliverySchemaVersion: Int
    let target: String
    let mode: String
    let runtimeGraph: MascotRuntimeGraph
    let release: MascotDeliveryRelease?
    let deliveryAccess: MascotDeliveryAccess?
    /// The whole delivery as Masko sent it, for the player, which reads
    /// fields the Mac's models drop (clip voices, speed inputs, `release.id`).
    let raw: MascotJSONValue

    enum CodingKeys: String, CodingKey {
        case deliverySchemaVersion
        case target
        case mode
        case runtimeGraph
        case release
        case deliveryAccess
    }

    init(from decoder: Decoder) throws {
        raw = try MascotJSONValue(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deliverySchemaVersion = try container.decode(Int.self, forKey: .deliverySchemaVersion)
        target = try container.decode(String.self, forKey: .target)
        mode = try container.decode(String.self, forKey: .mode)
        runtimeGraph = try container.decode(MascotRuntimeGraph.self, forKey: .runtimeGraph)
        release = try container.decodeIfPresent(MascotDeliveryRelease.self, forKey: .release)
        deliveryAccess = try container.decodeIfPresent(MascotDeliveryAccess.self, forKey: .deliveryAccess)
    }

    var deliveryJSON: Data? {
        raw.jsonData
    }
}

struct MascotDeliveryRelease: Decodable {
    let listingId: String?
    let slug: String?
    let mascotVersion: Int?
    let contentHash: String?
    let updatedAt: String?
    let resourceKind: SavedMascotResourceKind?
    let resourceId: String?
    let resourceVersionNumber: Int?
    let runtimeBuildId: String?
    let runtimeContentHash: String?
    let sourceListingId: String?
}

struct MascotRuntimeGraph: Decodable {
    let runtimeGraphSchemaVersion: Int
    let target: String?
    let version: String
    let name: String
    /// The canvas's own name, which a public release shows as its name.
    let canvasName: String?
    let initialNode: String
    let autoPlay: Bool
    let nodes: [MaskoAnimationNode]
    let edges: [MaskoAnimationEdge]
    let inputs: [MaskoAnimationInput]?
    let physics: PhysicsConfig?
    let presentation: MascotPresentationConfig?

    func toAnimationConfig() -> MaskoAnimationConfig {
        MaskoAnimationConfig(
            version: version,
            name: name,
            initialNode: initialNode,
            autoPlay: autoPlay,
            nodes: nodes,
            edges: edges,
            inputs: inputs,
            physics: physics,
            presentation: presentation
        )
    }
}

/// Response shape for GET /api/marketplace/{slug}/config.
struct MarketplaceConfigResponse: Decodable {
    let slug: String
    let listingId: String
    let name: String?
    let previewThumbnailUrl: String?
    let previewVideoUrl: String?
    let mascotVersion: Int
    let marketplaceReleaseContentHash: String?
    let marketplaceReleaseUpdatedAt: String
    let config: MaskoAnimationConfig?
    let accessReason: String?
    let delivery: MascotDeliveryResponse?

    enum CodingKeys: String, CodingKey {
        case slug
        case listingId = "listing_id"
        case name
        case previewThumbnailUrl = "preview_thumbnail_url"
        case previewVideoUrl = "preview_video_url"
        case mascotVersion = "mascot_version"
        case marketplaceReleaseContentHash = "marketplace_release_content_hash"
        case marketplaceReleaseUpdatedAt = "marketplace_release_updated_at"
        case config
        case accessReason = "access_reason"
        case delivery
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        slug = try container.decode(String.self, forKey: .slug)
        listingId = try container.decode(String.self, forKey: .listingId)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        previewThumbnailUrl = try container.decodeIfPresent(String.self, forKey: .previewThumbnailUrl)
        previewVideoUrl = try container.decodeIfPresent(String.self, forKey: .previewVideoUrl)

        guard let version = try container.decodeIfPresent(Int.self, forKey: .mascotVersion) else {
            throw DecodingError.keyNotFound(
                CodingKeys.mascotVersion,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Expected mascot_version"
                )
            )
        }
        mascotVersion = version

        marketplaceReleaseContentHash = try container.decodeIfPresent(String.self, forKey: .marketplaceReleaseContentHash)
        marketplaceReleaseUpdatedAt = try container.decode(String.self, forKey: .marketplaceReleaseUpdatedAt)
        config = try container.decodeIfPresent(MaskoAnimationConfig.self, forKey: .config)
        accessReason = try container.decodeIfPresent(String.self, forKey: .accessReason)
        delivery = try container.decodeIfPresent(MascotDeliveryResponse.self, forKey: .delivery)
    }

    /// Display name: prefer the marketplace listing's name over the
    /// embedded config.name (the two can legitimately differ).
    var playableConfig: MaskoAnimationConfig? {
        delivery?.runtimeGraph.toAnimationConfig() ?? config
    }

    var displayName: String { name ?? playableConfig?.name ?? slug }
}

/// Neutral delivery envelope for a Mascot owned by the signed-in account.
/// It intentionally has no marketplace slug or listing identity requirement.
struct OwnerMascotConfigResponse: Decodable {
    let resourceKind: SavedMascotResourceKind
    let resourceId: String
    let resourceVersionNumber: Int
    let runtimeBuildId: String
    let runtimeContentHash: String
    let sourceListingId: String?
    let name: String
    let config: MaskoAnimationConfig?
    let delivery: MascotDeliveryResponse?
    let accessReason: String?

    enum CodingKeys: String, CodingKey {
        case resourceKind = "resource_kind"
        case resourceId = "resource_id"
        case resourceVersionNumber = "resource_version_number"
        case runtimeBuildId = "runtime_build_id"
        case runtimeContentHash = "runtime_content_hash"
        case sourceListingId = "source_listing_id"
        case name
        case config
        case delivery
        case accessReason = "access_reason"
    }

    var playableConfig: MaskoAnimationConfig? {
        delivery?.runtimeGraph.toAnimationConfig() ?? config
    }
}

struct MarketplaceMascotUpdate {
    let mascotId: UUID
    let slug: String
    let listingId: String
    let name: String
    let previousVersion: Int?
    let mascotVersion: Int
    let config: MaskoAnimationConfig
}

struct OwnerMascotUpdate {
    let mascotId: UUID
    let name: String
    let previousVersion: Int?
    let resourceVersionNumber: Int
    let runtimeBuildId: String
    let runtimeContentHash: String
    let config: MaskoAnimationConfig
}

/// A public-link mascot that got a new release of its canvas.
struct PublicReleaseMascotUpdate {
    let mascotId: UUID
    let canvasId: String
    let name: String
    let previousNumber: Int?
    let number: Int
    let releaseId: String
    let config: MaskoAnimationConfig
}

enum OwnerMascotConfigOutcome {
    case success(OwnerMascotConfigResponse)
    case notFound
    case other(Int)
    case transport(Error)
}

@Observable
final class MascotStore {
    private(set) var mascots: [SavedMascot] = []
    private static let filename = "mascots.json"
    static let devSlugPrefix = "dev:"
    static let localEditSlugPrefix = "local-edit-"
    static let legacyLocalWorkspaceSlugPrefix = "local-workspace-"
    private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
        mascots = LocalStorage.load([SavedMascot].self, from: Self.filename) ?? []
        upgradeStoredMascotsIfNeeded()
        pruneDisallowedMascotsIfNeeded()
    }

    func reloadFromStorage(userId: String? = nil) {
        mascots = LocalStorage.load([SavedMascot].self, from: Self.filename, userId: userId) ?? []
        upgradeStoredMascotsIfNeeded()
        pruneDisallowedMascotsIfNeeded()
    }

    func clearInMemoryLibrary() {
        mascots = []
    }

    private func upgradeStoredMascotsIfNeeded() {
        var changed = false
        for idx in mascots.indices {
            if MascotConfigUpgrader.needsUpgrade(mascots[idx].config) {
                mascots[idx].config = MascotConfigUpgrader.upgrade(mascots[idx].config)
                changed = true
            }
            if Self.backfillMarketplaceResource(&mascots[idx]) {
                changed = true
            }
        }
        if changed { persist() }
    }

    /// Rows written before the neutral resource fields carry only a
    /// listingId. The installed inventory report needs a resourceKind, so
    /// such a row gets its marketplace identity filled in once.
    private static func backfillMarketplaceResource(_ mascot: inout SavedMascot) -> Bool {
        guard mascot.resourceKind == nil,
              !mascot.isPublicReleaseMascot,
              let listingId = mascot.listingId,
              !listingId.isEmpty
        else { return false }
        mascot.resourceKind = .marketplaceListing
        mascot.resourceId = listingId
        mascot.resourceVersionNumber = mascot.mascotVersion
        mascot.runtimeContentHash = mascot.marketplaceReleaseContentHash
        mascot.sourceListingId = listingId
        return true
    }

    private func pruneDisallowedMascotsIfNeeded() {
        let before = mascots.count
        mascots.removeAll { !$0.isAllowedLibraryMascot }
        let removed = before - mascots.count
        if removed > 0 {
            print("[MascotStore] pruned \(removed) non-marketplace mascot(s) from the library")
            persist()
        }
    }

    private func persist() {
        LocalStorage.save(mascots, to: Self.filename)
    }

    /// The part of a saved mascot the media cache needs. Decoding only the
    /// edge media and pose pictures keeps the scan readable when another
    /// build added fields this build does not know.
    private struct InstalledMascotVideos: Decodable {
        struct Config: Decodable {
            let edges: [Edge]
            let nodes: [Node]?
        }
        struct Edge: Decodable {
            let videos: MaskoAnimationVideos
            let sound: Sound?
        }
        struct Sound: Decodable { let url: String? }
        struct Node: Decodable { let transparentThumbnailUrl: String? }
        let config: Config
    }

    /// What the media cache and the delivery library must keep for every
    /// mascot installed on this Mac, read from the machine root and from
    /// every account folder, so another account that signs in on this Mac
    /// keeps its media too. Each file is read once and decoded twice: a
    /// minimal decode for the cache keys and a full one for the delivery
    /// fingerprints, so a file another build wrote can still give its cache
    /// keys. Either value is nil when some mascots file cannot be read that
    /// way; the caller then skips that eviction instead of guessing which
    /// files are still in use.
    /// Performance: reads each `mascots.json` once per launch (about 3 MB
    /// across six accounts on a heavy Mac), called off the main actor.
    static func installedMascotFootprint(
        appSupportDir: URL = LocalStorage.appSupportDir
    ) -> (cacheKeys: Set<String>?, fingerprints: Set<String>?) {
        struct Saved: Decodable { let config: MaskoAnimationConfig }
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(
            at: appSupportDir,
            includingPropertiesForKeys: [.isDirectoryKey]
        ))?.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        } ?? []
        var videos: [MaskoAnimationVideos]? = []
        var otherMedia: [String] = []
        var fingerprints: Set<String>? = []
        for folder in [appSupportDir] + folders {
            let file = folder.appendingPathComponent(filename)
            guard fm.fileExists(atPath: file.path) else { continue }
            guard let data = try? Data(contentsOf: file) else {
                print("[MascotStore] could not read \(file.path) for the media cache")
                return (nil, nil)
            }
            if let saved = try? JSONDecoder().decode([InstalledMascotVideos].self, from: data) {
                videos? += saved.flatMap { $0.config.edges.map(\.videos) }
                // The player shows pose pictures and plays edge sounds from
                // the same cache, so they stay with their mascot too.
                otherMedia += saved.flatMap { mascot in
                    mascot.config.edges.compactMap { $0.sound?.url }
                        + (mascot.config.nodes ?? []).compactMap(\.transparentThumbnailUrl)
                }
            } else {
                print("[MascotStore] could not read \(file.path) for the video cache")
                videos = nil
            }
            if let saved = try? JSONDecoder().decode([Saved].self, from: data) {
                fingerprints?.formUnion(saved.compactMap { MascotDeliveryFingerprint.of($0.config) })
            } else {
                fingerprints = nil
            }
        }
        let cacheKeys = videos.map { videos in
            VideoCache.referencedCacheKeys(in: videos)
                .union(otherMedia.compactMap(URL.init(string:)).map(VideoCache.cacheKey(for:)))
                .union(MascotDeliveryLibrary(folder: appSupportDir.appendingPathComponent("mascot-deliveries", isDirectory: true))
                    .mediaCacheKeys())
        }
        return (cacheKeys, fingerprints)
    }

    func installedMascotInventory(
        activeMascotId: UUID?
    ) -> [DesktopInstalledMascotReport] {
        mascots.compactMap { mascot in
            guard let resourceKind = mascot.resourceKind,
                  let resourceId = mascot.resourceId,
                  let resourceVersionNumber = mascot.resourceVersionNumber,
                  let runtimeContentHash = mascot.runtimeContentHash else {
                return nil
            }
            return DesktopInstalledMascotReport(
                resourceKind: resourceKind,
                resourceId: resourceId,
                resourceVersionNumber: resourceVersionNumber,
                runtimeBuildId: mascot.runtimeBuildId,
                runtimeContentHash: runtimeContentHash,
                isActive: mascot.id == activeMascotId
            )
        }
    }

    func marketplaceMascot(slug: String, listingId: String?) -> SavedMascot? {
        if let listingId,
           let mascot = mascots.first(where: {
               $0.isMarketplaceMascot && $0.listingId == listingId
           }) {
            return mascot
        }
        return mascots.first(where: {
            $0.isMarketplaceMascot && $0.templateSlug == slug
        })
    }

    /// A library copy of the listing, or a mascot that moved from it to a
    /// public link (Ko): either one means the listing is on this Mac, so the
    /// purchase sync must not install it a second time.
    func mascotDerivedFromListing(_ listingId: String) -> SavedMascot? {
        mascots.first {
            ($0.isOwnerMascot && $0.sourceListingId == listingId)
                || ($0.isPublicReleaseMascot && ($0.sourceListingId ?? $0.listingId) == listingId)
        }
    }

    /// Resolve the local mascot that fulfills one marketplace listing. A
    /// creator's owner delivery and a marketplace copy are two delivery forms
    /// of the same listing and must remain idempotent at install entry points.
    func mascotInstalledFromListing(
        slug: String,
        listingId: String?
    ) -> SavedMascot? {
        marketplaceMascot(slug: slug, listingId: listingId)
            ?? listingId.flatMap(mascotDerivedFromListing)
    }

    func ownerMascot(resourceId: String) -> SavedMascot? {
        mascots.first {
            $0.resourceKind == .mascot && $0.resourceId == resourceId
        }
    }

    static func fetchOwnerMascotConfig(
        mascotId: String,
        baseURL: String = Constants.maskoBaseURL
    ) async -> OwnerMascotConfigOutcome {
        let encodedId = mascotId.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed
        ) ?? mascotId
        guard let url = URL(
            string: "\(baseURL)/api/desktop/mascots/\(encodedId)/config?target=macos&formats=av1"
        ) else {
            return .other(-1)
        }
        guard let request = await AuthService.shared.authorizedRequest(url: url) else {
            return .other(401)
        }

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            switch status {
            case 200:
                do {
                    return .success(
                        try JSONDecoder().decode(
                            OwnerMascotConfigResponse.self,
                            from: data
                        )
                    )
                } catch {
                    return .transport(error)
                }
            case 404:
                return .notFound
            default:
                return .other(status)
            }
        } catch {
            return .transport(error)
        }
    }

    /// Pull a newer marketplace parent into the private mascot before asking
    /// for its signed runtime delivery. Core owns ancestry and the three-way
    /// merge; Desktop sees only the resulting owner mascot.
    private static func integrateMarketplaceParentUpdateIfAvailable(
        mascotId: String,
        baseURL: String = Constants.maskoBaseURL
    ) async {
        struct Resolution: Decodable { let mascotRef: String }
        struct SnapshotEnvelope: Decodable {
            struct Snapshot: Decodable {
                struct Available: Decodable {
                    let marketplaceListingVersionId: String
                }
                let updateAvailable: Available?
            }
            let mascot: Snapshot
        }

        guard let resolveURL = URL(
            string: "\(baseURL)/api/desktop/assistant/mascots/resolve"
        ), var resolveRequest = await AuthService.shared.authorizedRequest(
            url: resolveURL
        ) else { return }
        resolveRequest.httpMethod = "POST"
        resolveRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        resolveRequest.httpBody = try? JSONSerialization.data(
            withJSONObject: ["mascotId": mascotId]
        )

        do {
            let (resolveData, resolveResponse) = try await URLSession.shared.data(
                for: resolveRequest
            )
            guard (resolveResponse as? HTTPURLResponse)?.statusCode == 200,
                  let resolved = try? JSONDecoder().decode(
                    Resolution.self,
                    from: resolveData
                  ),
                  let encodedRef = resolved.mascotRef.addingPercentEncoding(
                    withAllowedCharacters: .urlPathAllowed
                  ),
                  let snapshotURL = URL(
                    string: "\(baseURL)/api/desktop/assistant/mascots/\(encodedRef)/snapshot"
                  ),
                  let snapshotRequest = await AuthService.shared.authorizedRequest(
                    url: snapshotURL
                  ) else { return }
            let (snapshotData, snapshotResponse) = try await URLSession.shared.data(
                for: snapshotRequest
            )
            guard (snapshotResponse as? HTTPURLResponse)?.statusCode == 200,
                  let available = try? JSONDecoder().decode(
                    SnapshotEnvelope.self,
                    from: snapshotData
                  ).mascot.updateAvailable else { return }

            guard let updateURL = URL(
                string: "\(baseURL)/api/desktop/assistant/mascots/\(encodedRef)/parent-update"
            ), var updateRequest = await AuthService.shared.authorizedRequest(
                url: updateURL
            ) else { return }
            updateRequest.httpMethod = "POST"
            updateRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            updateRequest.httpBody = try JSONSerialization.data(withJSONObject: [
                "action": "integrate",
                "operationId": "desktop-parent-\(mascotId)-\(available.marketplaceListingVersionId)"
            ])
            _ = try await URLSession.shared.data(for: updateRequest)
        } catch {
            print("[MascotStore] parent update check failed: \(error)")
        }
    }

    /// `analyticsProperties` join `desktop_mascot_installed`, such as a
    /// link's `play`.
    @discardableResult
    func installOwnerMascotAuthorization(
        _ response: OwnerMascotConfigResponse,
        analyticsProperties: [String: Any] = [:]
    ) -> OwnerMascotUpdate? {
        guard response.resourceKind == .mascot,
              let playableConfig = response.playableConfig else {
            return nil
        }
        let upgradedConfig = MascotConfigUpgrader.upgrade(playableConfig)
        Self.rememberDelivery(
            response.delivery,
            config: upgradedConfig,
            source: .owner(resourceId: response.resourceId)
        )
        let ownerIndex = mascots.firstIndex {
            $0.resourceKind == .mascot && $0.resourceId == response.resourceId
        }
        let sourceIndex = response.sourceListingId.flatMap { sourceListingId in
            mascots.firstIndex {
                $0.isMarketplaceMascot &&
                    ($0.listingId == sourceListingId || $0.sourceListingId == sourceListingId)
            }
        }
        let existingIndex = ownerIndex ?? sourceIndex
        let previousRuntimeBuildId = ownerIndex.flatMap { mascots[$0].runtimeBuildId }
        let previousRuntimeContentHash = ownerIndex.flatMap { mascots[$0].runtimeContentHash }
        let mascotId: UUID
        let previousVersion: Int?
        if let existingIndex {
            mascotId = mascots[existingIndex].id
            previousVersion = ownerIndex == nil
                ? nil
                : mascots[existingIndex].resourceVersionNumber
            // A credential refresh keeps the version and its install time.
            if ownerIndex == nil
                || previousVersion != response.resourceVersionNumber
                || previousRuntimeBuildId != response.runtimeBuildId
                || previousRuntimeContentHash != response.runtimeContentHash {
                mascots[existingIndex].versionInstalledAt = now()
            }
            mascots[existingIndex].name = response.name
            mascots[existingIndex].config = upgradedConfig
            mascots[existingIndex].resourceKind = .mascot
            mascots[existingIndex].resourceId = response.resourceId
            mascots[existingIndex].resourceVersionNumber = response.resourceVersionNumber
            mascots[existingIndex].runtimeBuildId = response.runtimeBuildId
            mascots[existingIndex].runtimeContentHash = response.runtimeContentHash
            mascots[existingIndex].sourceListingId = response.sourceListingId
            if let sourceListingId = response.sourceListingId {
                mascots[existingIndex].listingId = sourceListingId
            }
            mascots[existingIndex].deliveryAccess = response.delivery?.deliveryAccess
        } else {
            mascotId = UUID()
            previousVersion = nil
            let installedAt = now()
            mascots.insert(
                SavedMascot(
                    id: mascotId,
                    name: response.name,
                    config: upgradedConfig,
                    addedAt: installedAt,
                    deliveryAccess: response.delivery?.deliveryAccess,
                    resourceKind: .mascot,
                    resourceId: response.resourceId,
                    resourceVersionNumber: response.resourceVersionNumber,
                    runtimeBuildId: response.runtimeBuildId,
                    runtimeContentHash: response.runtimeContentHash,
                    sourceListingId: response.sourceListingId,
                    versionInstalledAt: installedAt
                ),
                at: 0
            )
        }
        if let sourceListingId = response.sourceListingId {
            mascots.removeAll {
                $0.id != mascotId &&
                    ($0.listingId == sourceListingId || $0.sourceListingId == sourceListingId)
            }
        }
        persist()
        AnalyticsService.shared.track(.mascotInstalled, properties: [
            "mascot_name": response.name,
            "mascot_id": response.resourceId,
            "mascot_version": response.resourceVersionNumber,
            "runtime_build_id": response.runtimeBuildId,
            "source": previousVersion == nil ? "owner_mascot" : "owner_mascot_update",
        ].merging(analyticsProperties) { current, _ in current })
        Task.detached { [config = upgradedConfig] in
            await VideoCache.shared.preload(config: config)
        }
        return OwnerMascotUpdate(
            mascotId: mascotId,
            name: response.name,
            previousVersion: previousVersion,
            resourceVersionNumber: response.resourceVersionNumber,
            runtimeBuildId: response.runtimeBuildId,
            runtimeContentHash: response.runtimeContentHash,
            config: upgradedConfig
        )
    }

    /// Only display metadata changes. Frozen configs, runtime identities and playback stay intact.
    @discardableResult
    func updateOwnerMascotName(mascotId: String, name: String) -> Bool {
        guard let index = mascots.firstIndex(where: { $0.isOwnerMascot && $0.resourceId == mascotId }),
              mascots[index].name != name else { return false }
        mascots[index].name = name
        persist()
        return true
    }

    static func shouldApplyOwnerMascotUpdate(
        local mascot: SavedMascot,
        fresh: OwnerMascotConfigResponse
    ) -> Bool {
        if fresh.resourceVersionNumber > (mascot.resourceVersionNumber ?? 0) {
            return true
        }
        if fresh.runtimeBuildId != mascot.runtimeBuildId ||
            fresh.runtimeContentHash != mascot.runtimeContentHash {
            return true
        }
        return mascot.deliveryAccess?.needsCredentialRefresh() == true
    }

    func checkOwnerMascotUpdates() async -> [OwnerMascotUpdate] {
        guard let context = await AuthService.shared.authenticatedDesktopContext() else { return [] }
        let tracked = mascots.filter { $0.isOwnerMascot }
        var updates: [OwnerMascotUpdate] = []
        for mascot in tracked {
            guard let resourceId = mascot.resourceId else { continue }
            if mascot.sourceListingId != nil {
                await Self.integrateMarketplaceParentUpdateIfAvailable(
                    mascotId: resourceId
                )
            }
            guard case .success(let fresh) = await Self.fetchOwnerMascotConfig(
                mascotId: resourceId
            ) else {
                continue
            }
            if let update = await MainActor.run(body: { () -> OwnerMascotUpdate? in
                guard AuthService.shared.isCurrent(context),
                      let current = self.mascots.first(where: { $0.id == mascot.id }),
                      current.name == mascot.name else { return nil }
                // Name-only changes bypass installation and never restart playback.
                self.updateOwnerMascotName(mascotId: resourceId, name: fresh.name)
                guard Self.shouldApplyOwnerMascotUpdate(local: current, fresh: fresh) else {
                    // A mascot installed before the Mac kept deliveries gets
                    // its delivery from this check, once. It is the same
                    // release, so it is kept for the saved config, even when
                    // Masko now writes the graph a little differently.
                    Self.rememberDeliveryIfMissing(
                        fresh.delivery,
                        config: current.config,
                        source: .owner(resourceId: resourceId)
                    )
                    return nil
                }
                return self.installOwnerMascotAuthorization(fresh)
            }) {
                updates.append(update)
            }
        }
        return updates
    }

    /// Add or replace a local dev mascot installed from a v1 canvas export.
    /// Dev installs are intentionally excluded from marketplace metadata:
    /// no listing id, no mascot version, no ownership/update semantics.
    @discardableResult
    func addOrUpdateFromDev(config: MaskoAnimationConfig, slug: String?) -> SavedMascot {
        let config = MascotConfigUpgrader.upgrade(config)
        let normalizedSlug = Self.devTemplateSlug(for: slug ?? config.name)
        mascots.removeAll { mascot in
            mascot.templateSlug == normalizedSlug ||
            (mascot.templateSlug?.hasPrefix(Self.devSlugPrefix) == true && mascot.name == config.name)
        }
        let mascot = SavedMascot(
            id: UUID(),
            name: config.name,
            config: config,
            addedAt: Date(),
            templateSlug: normalizedSlug
        )
        mascots.insert(mascot, at: 0)
        persist()
        AnalyticsService.shared.track(.mascotInstalled, properties: [
            "mascot_name": config.name,
            "mascot_slug": normalizedSlug,
            "source": "dev_canvas_export",
        ])
        return mascot
    }

    @discardableResult
    func removeDevMascots(slug: String?, name: String?) -> Int {
        let normalizedSlug = slug.map(Self.devTemplateSlug)
        let before = mascots.count
        mascots.removeAll { mascot in
            guard mascot.templateSlug?.hasPrefix(Self.devSlugPrefix) == true else { return false }
            if let normalizedSlug {
                return mascot.templateSlug == normalizedSlug
            }
            if let name {
                return mascot.name == name
            }
            return true
        }
        let removed = before - mascots.count
        if removed > 0 { persist() }
        return removed
    }

    private static func devTemplateSlug(for value: String) -> String {
        let slug = value
            .lowercased()
            .map { character -> Character in
                character.isLetter || character.isNumber ? character : "-"
            }
            .reduce(into: "") { partial, character in
                if character == "-", partial.last == "-" { return }
                partial.append(character)
            }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "\(devSlugPrefix)\(slug.isEmpty ? "canvas-export" : slug)"
    }

    // MARK: - Marketplace (new)


    /// Outcome of a marketplace config fetch. Callers that need to react
    /// differently to "the server said you don't own this anymore" vs
    /// "network hiccup" should use `fetchMarketplaceConfigOutcome`.
    enum MarketplaceConfigOutcome {
        case success(MarketplaceConfigResponse)
        case revoked              // HTTP 402 — ownership no longer valid
        case notFound             // HTTP 404 — listing delisted or gone
        case needsDesktopAuth
        case accountMismatch(ownerEmail: String?)
        case tokenExpired
        case tokenUsed
        case listingReplaced(MarketplaceListingReplacement)
        case other(Int)           // any other HTTP failure
        case transport(Error)     // network / decode error
    }

    struct MarketplaceListingReplacement: Decodable, Equatable {
        let listingId: String?
        let slug: String?
        let name: String?

        enum CodingKeys: String, CodingKey {
            case listingId = "replacement_listing_id"
            case slug = "replacement_slug"
            case name = "replacement_name"
        }
    }

    struct MarketplaceConfigErrorResponse: Decodable {
        let code: String?
        let ownerEmail: String?
        let replacement: MarketplaceListingReplacement

        enum CodingKeys: String, CodingKey {
            case code
            case ownerEmail = "owner_email"
            case replacementListingId = "replacement_listing_id"
            case replacementSlug = "replacement_slug"
            case replacementName = "replacement_name"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            code = try container.decodeIfPresent(String.self, forKey: .code)
            ownerEmail = try container.decodeIfPresent(String.self, forKey: .ownerEmail)
            replacement = MarketplaceListingReplacement(
                listingId: try container.decodeIfPresent(String.self, forKey: .replacementListingId),
                slug: try container.decodeIfPresent(String.self, forKey: .replacementSlug),
                name: try container.decodeIfPresent(String.self, forKey: .replacementName)
            )
        }
    }

    /// Fetch a marketplace mascot config and surface the HTTP outcome so
    /// callers can distinguish permanent failures (revoked/delisted) from
    /// transient ones (network, 5xx).
    static func fetchMarketplaceConfigOutcome(
        slug: String,
        listingId: String? = nil,
        token: String? = nil,
        preview: Bool = false,
        baseURL: String = Constants.maskoBaseURL
    ) async -> MarketplaceConfigOutcome {
        let path = listingId.map { "/api/marketplace/listings/\($0)/config" }
            ?? "/api/marketplace/\(slug)/config"
        var components = URLComponents(string: "\(baseURL)\(path)")
        // AV1 for every clip that has one; the delivery keeps HEVC for the rest.
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "target", value: "macos"),
            URLQueryItem(name: "formats", value: "av1")
        ]
        if let token {
            queryItems.append(URLQueryItem(name: "token", value: token))
        }
        if preview {
            queryItems.append(URLQueryItem(name: "preview", value: "1"))
        }
        if !queryItems.isEmpty {
            components?.queryItems = queryItems
        }
        guard let url = components?.url else {
            return .other(-1)
        }

        let request = await (AuthService.shared.authorizedRequest(url: url) ?? URLRequest(url: url))

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            switch status {
            case 200:
                do {
                    let decoded = try JSONDecoder().decode(MarketplaceConfigResponse.self, from: data)
                    return .success(decoded)
                } catch {
                    return .transport(error)
                }
            case 401:
                if Self.errorCode(from: data) == "desktop_auth_required" {
                    return .needsDesktopAuth
                }
                print("[MascotStore] fetchMarketplaceConfig \(slug) unauthorized (HTTP 401)")
                return .other(status)
            case 402:
                print("[MascotStore] fetchMarketplaceConfig \(slug) revoked (HTTP 402)")
                return .revoked
            case 409:
                let body = Self.errorBody(from: data)
                switch body?.code {
                case "account_mismatch":
                    return .accountMismatch(ownerEmail: body?.ownerEmail)
                case "install_token_used":
                    return .tokenUsed
                case "listing_replaced":
                    return .listingReplaced(body?.replacement ?? MarketplaceListingReplacement(listingId: nil, slug: nil, name: nil))
                default:
                    return .other(status)
                }
            case 410:
                if Self.errorCode(from: data) == "install_token_expired" {
                    return .tokenExpired
                }
                return .other(status)
            case 404:
                print("[MascotStore] fetchMarketplaceConfig \(slug) not found (HTTP 404)")
                return .notFound
            default:
                print("[MascotStore] fetchMarketplaceConfig \(slug) failed: HTTP \(status)")
                return .other(status)
            }
        } catch {
            print("[MascotStore] fetchMarketplaceConfig \(slug) error: \(error)")
            return .transport(error)
        }
    }

    private static func errorCode(from data: Data) -> String? {
        errorBody(from: data)?.code
    }

    private static func errorBody(from data: Data) -> MarketplaceConfigErrorResponse? {
        try? JSONDecoder().decode(MarketplaceConfigErrorResponse.self, from: data)
    }

    /// Convenience wrapper — returns nil on any failure, for callers that
    /// don't need to distinguish failure modes.
    static func fetchMarketplaceConfig(
        slug: String,
        listingId: String? = nil,
        token: String? = nil,
        preview: Bool = false,
        baseURL: String = Constants.maskoBaseURL
    ) async -> MarketplaceConfigResponse? {
        if case .success(let response) = await fetchMarketplaceConfigOutcome(
            slug: slug,
            listingId: listingId,
            token: token,
            preview: preview,
            baseURL: baseURL
        ) {
            return response
        }
        return nil
    }

    /// Apply a marketplace config already returned by the authenticated
    /// desktop authorization endpoint (the web's "Open in Desktop" link).
    /// Returns false when the config has no playable graph or its first loop
    /// cannot be downloaded, so nothing half-installed reaches the library.
    @MainActor
    func installMarketplaceAuthorization(
        _ response: MarketplaceConfigResponse,
        analyticsProperties: [String: Any] = [:]
    ) async -> Bool {
        let slug = response.slug

        if let existing = mascotInstalledFromListing(
            slug: slug,
            listingId: response.listingId
        ), (existing.mascotVersion ?? 0) >= response.mascotVersion {
            if existing.mascotVersion == response.mascotVersion {
                Self.rememberDeliveryIfMissing(
                    response.delivery,
                    config: existing.config,
                    source: .marketplace(slug: slug, listingId: response.listingId)
                )
            }
            return true
        }

        guard let playableConfig = response.playableConfig else {
            print("[MascotStore] installMarketplaceAuthorization: missing playable graph for slug=\(slug)")
            return false
        }

        let preloadResult = await VideoCache.shared.preloadInitialLoop(in: playableConfig)
        switch preloadResult {
        case .cached, .downloaded:
            break
        case .missingInitialLoop, .forbidden, .failed:
            print("[MascotStore] installMarketplaceAuthorization: first loop failed for slug=\(slug) result=\(preloadResult)")
            return false
        }

        if marketplaceMascot(slug: slug, listingId: response.listingId) != nil {
            return applyMarketplaceUpdate(
                slug: slug,
                listingId: response.listingId,
                response: response,
                analyticsProperties: analyticsProperties
            ) != nil
        }
        return addOrReplaceFromMarketplace(response, analyticsProperties: analyticsProperties)
    }

    /// Install or replace a mascot from the marketplace. Idempotent on slug
    /// collision: reinstalling gets the latest config, never duplicates rows.
    /// Kicks off a tiered preload so the install UI unblocks once the initial
    /// node's loop video is cached.
    func addOrReplaceFromMarketplace(
        _ response: MarketplaceConfigResponse,
        analyticsProperties: [String: Any] = [:]
    ) -> Bool {
        let slug = response.slug
        if mascotInstalledFromListing(
            slug: slug,
            listingId: response.listingId
        ) != nil {
            return true
        }
        guard let playableConfig = response.playableConfig else {
            print("[MascotStore] addOrReplaceFromMarketplace: missing playable graph for slug=\(slug)")
            return false
        }
        let upgradedConfig = MascotConfigUpgrader.upgrade(playableConfig)
        Self.rememberDelivery(
            response.delivery,
            config: upgradedConfig,
            source: .marketplace(slug: slug, listingId: response.listingId)
        )
        mascots.removeAll {
            $0.isMarketplaceMascot &&
                ($0.listingId == response.listingId ||
                    ($0.listingId == nil && $0.templateSlug == slug))
        }
        let installedAt = now()
        let mascot = SavedMascot(
            id: UUID(),
            name: response.displayName,
            config: upgradedConfig,
            addedAt: installedAt,
            templateSlug: slug,
            listingId: response.listingId,
            mascotVersion: response.mascotVersion,
            marketplaceReleaseContentHash: response.marketplaceReleaseContentHash,
            previewVideoUrl: response.previewVideoUrl,
            deliveryAccess: response.delivery?.deliveryAccess,
            resourceKind: .marketplaceListing,
            resourceId: response.listingId,
            resourceVersionNumber: response.mascotVersion,
            runtimeBuildId: response.delivery?.release?.runtimeBuildId,
            runtimeContentHash: response.marketplaceReleaseContentHash,
            sourceListingId: response.listingId,
            versionInstalledAt: installedAt
        )
        mascots.insert(mascot, at: 0)
        persist()
        AnalyticsService.shared.track(.mascotInstalled, properties: [
            "mascot_name": response.displayName,
            "mascot_slug": slug,
            "listing_id": response.listingId,
            "mascot_version": response.mascotVersion,
            "source": "marketplace",
            "access_reason": response.accessReason ?? "unknown",
        ].merging(analyticsProperties) { current, _ in current })

        Task.detached { [config = upgradedConfig] in
            await VideoCache.shared.preload(config: config, marketplaceSlug: slug)
        }
        return true
    }

    /// Update an already-installed marketplace mascot to a newer version.
    /// Replaces config in place, preserves the SavedMascot id so UI state
    /// (favourites, currently-active, etc.) survives the update.
    func applyMarketplaceUpdate(
        slug: String,
        listingId: String? = nil,
        response: MarketplaceConfigResponse,
        analyticsProperties: [String: Any] = [:]
    ) -> MarketplaceMascotUpdate? {
        guard let idx = mascots.firstIndex(where: {
            guard $0.isMarketplaceMascot else { return false }
            if let listingId, $0.listingId == listingId { return true }
            return $0.templateSlug == slug
        }) else {
            return nil
        }
        guard let playableConfig = response.playableConfig else {
            print("[MascotStore] applyMarketplaceUpdate: missing playable graph for slug=\(slug)")
            return nil
        }
        let upgradedConfig = MascotConfigUpgrader.upgrade(playableConfig)
        Self.rememberDelivery(
            response.delivery,
            config: upgradedConfig,
            source: .marketplace(slug: response.slug, listingId: response.listingId)
        )
        let previousVersion = mascots[idx].mascotVersion
        // A same-release metadata repair keeps the version's install time.
        if previousVersion != response.mascotVersion
            || mascots[idx].listingId != response.listingId
            || mascots[idx].marketplaceReleaseContentHash != response.marketplaceReleaseContentHash {
            mascots[idx].versionInstalledAt = now()
        }
        mascots[idx].name = response.displayName
        mascots[idx].config = upgradedConfig
        mascots[idx].templateSlug = response.slug
        mascots[idx].listingId = response.listingId
        mascots[idx].mascotVersion = response.mascotVersion
        mascots[idx].marketplaceReleaseContentHash = response.marketplaceReleaseContentHash
        mascots[idx].previewVideoUrl = response.previewVideoUrl
        mascots[idx].deliveryAccess = response.delivery?.deliveryAccess
        mascots[idx].resourceKind = .marketplaceListing
        mascots[idx].resourceId = response.listingId
        mascots[idx].resourceVersionNumber = response.mascotVersion
        mascots[idx].runtimeBuildId = response.delivery?.release?.runtimeBuildId
        mascots[idx].runtimeContentHash = response.marketplaceReleaseContentHash
        mascots[idx].sourceListingId = response.listingId
        persist()
        AnalyticsService.shared.track(.mascotInstalled, properties: [
            "mascot_name": response.displayName,
            "mascot_slug": slug,
            "listing_id": response.listingId,
            "mascot_version": response.mascotVersion,
            "previous_version": previousVersion ?? 0,
            "source": "marketplace_update",
            "access_reason": response.accessReason ?? "unknown",
        ].merging(analyticsProperties) { current, _ in current })

        let mascotId = mascots[idx].id
        Task.detached { [config = upgradedConfig] in
            await VideoCache.shared.preload(config: config, marketplaceSlug: slug)
        }
        return MarketplaceMascotUpdate(
            mascotId: mascotId,
            slug: response.slug,
            listingId: response.listingId,
            name: response.displayName,
            previousVersion: previousVersion,
            mascotVersion: response.mascotVersion,
            config: upgradedConfig
        )
    }

    /// Persist freshly signed delivery URLs without presenting a mascot
    /// release update. The release identity remains unchanged, but callers get
    /// a runtime update so an active overlay immediately stops using stale URLs.
    func applyMarketplaceDeliveryRefresh(
        slug: String,
        listingId: String? = nil,
        response: MarketplaceConfigResponse
    ) -> MarketplaceMascotUpdate? {
        guard let idx = mascots.firstIndex(where: {
            if let listingId, $0.listingId == listingId { return true }
            return $0.templateSlug == slug
        }) else {
            return nil
        }
        guard let playableConfig = response.playableConfig,
              let freshAccess = response.delivery?.deliveryAccess,
              freshAccess.urlMode == "signed",
              !freshAccess.needsCredentialRefresh(safetyWindow: 0),
              let currentListingId = mascots[idx].listingId else {
            return nil
        }

        let upgradedConfig = MascotConfigUpgrader.upgrade(playableConfig)
        Self.rememberDelivery(
            response.delivery,
            config: upgradedConfig,
            source: .marketplace(slug: mascots[idx].templateSlug ?? slug, listingId: currentListingId)
        )
        let previousVersion = mascots[idx].mascotVersion
        mascots[idx].config = upgradedConfig
        mascots[idx].previewVideoUrl = response.previewVideoUrl
        mascots[idx].deliveryAccess = freshAccess
        persist()

        return MarketplaceMascotUpdate(
            mascotId: mascots[idx].id,
            slug: mascots[idx].templateSlug ?? slug,
            listingId: currentListingId,
            name: mascots[idx].name,
            previousVersion: previousVersion,
            mascotVersion: mascots[idx].mascotVersion ?? response.mascotVersion,
            config: upgradedConfig
        )
    }

    // MARK: - Sync & update polling

    /// Pull every marketplace mascot the signed-in user owns (direct or via
    /// their org) and install the ones we don't already have. Runs when the
    /// user signs in to the desktop so purchases they made on the web show
    /// up automatically. Also bumps any that have a newer mascot_version.
    func syncMarketplacePurchases() async -> [MarketplaceMascotUpdate] {
        struct OwnedListing: Decodable {
            let slug: String
            let listingId: String
            let name: String
            let mascotVersion: Int
            let ownedVia: String

            enum CodingKeys: String, CodingKey {
                case slug, name
                case listingId = "listing_id"
                case mascotVersion = "mascot_version"
                case ownedVia = "owned_via"
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                slug = try container.decode(String.self, forKey: .slug)
                listingId = try container.decode(String.self, forKey: .listingId)
                name = try container.decode(String.self, forKey: .name)
                ownedVia = try container.decode(String.self, forKey: .ownedVia)
                guard let version = try container.decodeIfPresent(Int.self, forKey: .mascotVersion) else {
                    throw DecodingError.keyNotFound(
                        CodingKeys.mascotVersion,
                        DecodingError.Context(
                            codingPath: decoder.codingPath,
                            debugDescription: "Expected mascot_version"
                        )
                    )
                }
                mascotVersion = version
            }
        }
        struct MyPurchasesResponse: Decodable {
            let listings: [OwnedListing]
        }

        guard let url = URL(string: "\(Constants.maskoBaseURL)/api/marketplace/my-purchases"),
              let request = await AuthService.shared.authorizedRequest(url: url) else {
            return []
        }
        var updates: [MarketplaceMascotUpdate] = []
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                print("[MascotStore] syncMarketplacePurchases failed: HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
                return []
            }
            let decoded = try JSONDecoder().decode(MyPurchasesResponse.self, from: data)
            print("[MascotStore] syncMarketplacePurchases: user owns \(decoded.listings.count) listing(s)")
            for owned in decoded.listings {
                if mascotDerivedFromListing(owned.listingId) != nil {
                    continue
                }
                let existing = marketplaceMascot(slug: owned.slug, listingId: owned.listingId)
                let wasNewInstall = existing == nil
                guard existing == nil || (existing?.mascotVersion ?? 0) < owned.mascotVersion else {
                    continue
                }
                guard let config = await Self.fetchMarketplaceConfig(slug: owned.slug, listingId: owned.listingId) else {
                    continue
                }
                let update = await MainActor.run { () -> MarketplaceMascotUpdate? in
                    if wasNewInstall {
                        _ = self.addOrReplaceFromMarketplace(config)
                    } else {
                        return self.applyMarketplaceUpdate(slug: owned.slug, listingId: owned.listingId, response: config)
                    }
                    return nil
                }
                if let update {
                    updates.append(update)
                }
            }
        } catch {
            print("[MascotStore] syncMarketplacePurchases error: \(error)")
        }
        return updates
    }

    /// Poll the server for updates to every marketplace-installed mascot.
    /// Call once on app launch. Latest-wins: if the server reports a higher
    /// mascot_version, we replace the stored config and re-preload any
    /// new/changed videos. HTTP 402 means the account no longer owns the
    /// mascot (refund, revocation, withdrawn default grant) and removes it.
    func checkMarketplaceUpdates() async -> [MarketplaceMascotUpdate] {
        let tracked = mascots.filter {
            $0.isMarketplaceMascot && $0.listingId != nil && $0.templateSlug != nil
        }
        var updates: [MarketplaceMascotUpdate] = []
        for mascot in tracked {
            guard let slug = mascot.templateSlug,
                  let localVersion = mascot.mascotVersion else { continue }
            let outcome = await Self.fetchMarketplaceConfigOutcome(slug: slug, listingId: mascot.listingId)
            let fresh: MarketplaceConfigResponse
            let shouldReplaceListing: Bool
            switch outcome {
            case .success(let response):
                fresh = response
                shouldReplaceListing = false
            case .listingReplaced(let replacement):
                guard let replacementListingId = replacement.listingId,
                      case .success(let response) = await Self.fetchMarketplaceConfigOutcome(
                        slug: replacement.slug ?? slug,
                        listingId: replacementListingId
                      ) else {
                    continue
                }
                fresh = response
                shouldReplaceListing = true
            case .revoked:
                await MainActor.run {
                    self.removeRevokedMarketplaceMascot(id: mascot.id)
                }
                continue
            default:
                continue
            }
            if Self.shouldApplyMarketplaceUpdate(
                local: mascot,
                localVersion: localVersion,
                fresh: fresh,
                shouldReplaceListing: shouldReplaceListing
            ) {
                let update = await MainActor.run {
                    self.applyMarketplaceUpdate(slug: slug, listingId: mascot.listingId, response: fresh)
                }
                if let update {
                    updates.append(update)
                }
            } else if mascot.deliveryAccess?.needsCredentialRefresh() == true {
                // Performance: one ISO-8601 parse per installed mascot during
                // the existing 30-minute poll, with no additional request.
                let update = await MainActor.run {
                    self.applyMarketplaceDeliveryRefresh(
                        slug: slug,
                        listingId: mascot.listingId,
                        response: fresh
                    )
                }
                if let update {
                    updates.append(update)
                } else {
                    Self.rememberDeliveryIfMissing(
                        fresh.delivery,
                        config: mascot.config,
                        source: .marketplace(slug: slug, listingId: mascot.listingId)
                    )
                }
            } else {
                // A mascot installed before the Mac kept deliveries gets its
                // delivery from this check, once. It is the same release, so
                // it is kept for the saved config, even when Masko now writes
                // the graph a little differently (renamed inputs, operator
                // symbols).
                Self.rememberDeliveryIfMissing(
                    fresh.delivery,
                    config: mascot.config,
                    source: .marketplace(slug: slug, listingId: mascot.listingId)
                )
            }
        }
        return updates
    }

    // MARK: - Masko for Mac library

    /// Adds mascots copied from Masko for Mac (`MaskoForMacLibrary`), as
    /// saved there. One already in this library, by id or by what it plays
    /// (the same public canvas, account mascot or listing), is left as it
    /// is. Returns the mascots added.
    @discardableResult
    func addFromMaskoForMac(_ copied: [SavedMascot]) -> [SavedMascot] {
        var added: [SavedMascot] = []
        for mascot in copied where mascot.isAllowedLibraryMascot {
            let source = mascot.publicCanvasId ?? mascot.resourceId ?? mascot.listingId
            let known = mascots.contains { existing in
                existing.id == mascot.id
                    || (source != nil && source == (existing.publicCanvasId ?? existing.resourceId ?? existing.listingId))
            }
            guard !known else { continue }
            mascots.append(mascot)
            added.append(mascot)
        }
        if !added.isEmpty { persist() }
        return added
    }

    // MARK: - Public releases

    func publicReleaseMascot(canvasId: String) -> SavedMascot? {
        mascots.first { $0.isPublicReleaseMascot && $0.publicCanvasId == canvasId }
    }

    /// Installs a canvas's public release, or moves the installed copy to it.
    /// Idempotent per canvas: one saved mascot per public link, whose id
    /// survives every new release. Returns the saved mascot.
    @discardableResult
    func installPublicRelease(
        _ release: PublicCanvasRelease,
        analyticsProperties: [String: Any] = [:]
    ) -> SavedMascot? {
        if let existing = publicReleaseMascot(canvasId: release.canvasId) {
            // The same canvas from another link (public, or a new key) is
            // applied too, so later fetches follow the link given last.
            guard Self.shouldApplyPublicReleaseUpdate(local: existing, fresh: release)
                    || existing.appDeliveryLink != release.appLink?.absoluteString else {
                Self.rememberDeliveryIfMissing(
                    release.delivery,
                    config: existing.config,
                    source: Self.deliverySource(for: release)
                )
                return existing
            }
            guard let update = applyPublicReleaseUpdate(release, analyticsProperties: analyticsProperties) else {
                return nil
            }
            return mascots.first { $0.id == update.mascotId }
        }
        let config = MascotConfigUpgrader.upgrade(release.config)
        Self.rememberDelivery(release.delivery, config: config, source: Self.deliverySource(for: release))
        let installedAt = now()
        let mascot = SavedMascot(
            id: UUID(),
            name: release.displayName,
            config: config,
            addedAt: installedAt,
            deliveryAccess: release.delivery.deliveryAccess,
            versionInstalledAt: installedAt,
            publicCanvasId: release.canvasId,
            publicReleaseId: release.releaseId,
            publicReleaseNumber: release.number,
            appDeliveryLink: release.appLink?.absoluteString
        )
        mascots.insert(mascot, at: 0)
        persist()
        AnalyticsService.shared.track(.mascotInstalled, properties: [
            "mascot_name": release.displayName,
            "canvas_id": release.canvasId,
            "release_id": release.releaseId,
            "release_number": release.number,
            "source": release.appLink == nil ? "public_release" : "app_link",
        ].merging(analyticsProperties) { current, _ in current })
        Task.detached { [config] in
            await VideoCache.shared.preload(config: config)
        }
        return mascot
    }

    /// Replaces an installed public mascot's config and delivery with a new
    /// release, in place: the saved mascot keeps its id, so whether it is
    /// the active one does not change.
    func applyPublicReleaseUpdate(
        _ release: PublicCanvasRelease,
        analyticsProperties: [String: Any] = [:]
    ) -> PublicReleaseMascotUpdate? {
        guard let idx = mascots.firstIndex(where: {
            $0.isPublicReleaseMascot && $0.publicCanvasId == release.canvasId
        }) else { return nil }
        let config = MascotConfigUpgrader.upgrade(release.config)
        Self.rememberDelivery(release.delivery, config: config, source: Self.deliverySource(for: release))
        let previousNumber = mascots[idx].publicReleaseNumber
        let isLinkRefresh = mascots[idx].publicReleaseId == release.releaseId
        mascots[idx].name = release.displayName
        mascots[idx].config = config
        mascots[idx].deliveryAccess = release.delivery.deliveryAccess
        mascots[idx].publicReleaseId = release.releaseId
        mascots[idx].publicReleaseNumber = release.number
        mascots[idx].appDeliveryLink = release.appLink?.absoluteString
        if !isLinkRefresh {
            mascots[idx].versionInstalledAt = now()
        }
        persist()
        Task.detached { [config] in
            await VideoCache.shared.preload(config: config)
        }
        let update = PublicReleaseMascotUpdate(
            mascotId: mascots[idx].id,
            canvasId: release.canvasId,
            name: release.displayName,
            previousNumber: previousNumber,
            number: release.number,
            releaseId: release.releaseId,
            config: config
        )
        // Same release with renewed signed links: not a new install.
        guard !isLinkRefresh else { return update }
        AnalyticsService.shared.track(.mascotInstalled, properties: [
            "mascot_name": release.displayName,
            "canvas_id": release.canvasId,
            "release_id": release.releaseId,
            "release_number": release.number,
            "previous_release_number": previousNumber ?? 0,
            "source": "public_release_update",
        ].merging(analyticsProperties) { current, _ in current })
        return update
    }

    /// Where a release's delivery is fetched again: its app link when it
    /// came from one, else the public route.
    static func deliverySource(for release: PublicCanvasRelease) -> MascotDeliverySource {
        if let link = release.appLink {
            return .appLink(canvasId: release.canvasId, link: link.absoluteString)
        }
        return .publicRelease(canvasId: release.canvasId)
    }

    /// A new release is a new `release_id`; the number alone is not
    /// trusted, since a canvas could be released again from scratch.
    /// A mascot from a private app link also takes the same release again
    /// when its signed links are about to expire.
    static func shouldApplyPublicReleaseUpdate(local mascot: SavedMascot, fresh: PublicCanvasRelease) -> Bool {
        mascot.publicReleaseId != fresh.releaseId
            || mascot.deliveryAccess?.needsCredentialRefresh() == true
    }

    /// Reads every public-link mascot's current release, in the same poll as
    /// the marketplace check, and moves the ones with a new release to it. A
    /// canvas with no public release any more (404) keeps playing the
    /// release this Mac has, like a listing that left the marketplace.
    /// Needs no account.
    func checkPublicReleaseUpdates(
        fetch: (SavedMascot) async -> PublicCanvasReleaseOutcome = { await PublicCanvasReleaseClient.fetch(for: $0) }
    ) async -> [PublicReleaseMascotUpdate] {
        let tracked = mascots.filter(\.isPublicReleaseMascot)
        var updates: [PublicReleaseMascotUpdate] = []
        for mascot in tracked {
            guard mascot.publicCanvasId != nil,
                  case .success(let fresh) = await fetch(mascot) else { continue }
            let update = await MainActor.run { () -> PublicReleaseMascotUpdate? in
                guard let current = self.mascots.first(where: { $0.id == mascot.id }) else { return nil }
                guard Self.shouldApplyPublicReleaseUpdate(local: current, fresh: fresh) else {
                    Self.rememberDeliveryIfMissing(
                        fresh.delivery,
                        config: current.config,
                        source: Self.deliverySource(for: fresh)
                    )
                    return nil
                }
                return self.applyPublicReleaseUpdate(fresh)
            }
            if let update {
                updates.append(update)
            }
        }
        return updates
    }

    // MARK: - Release deliveries for the player

    /// Keeps the release delivery Masko sent with an installed config, so
    /// the player reads every field the config drops.
    static func rememberDelivery(
        _ delivery: MascotDeliveryResponse?,
        config: MaskoAnimationConfig,
        source: MascotDeliverySource,
        library: MascotDeliveryLibrary = .shared
    ) {
        guard let data = delivery?.deliveryJSON else { return }
        library.save(delivery: data, for: config, source: source)
    }

    static func rememberDeliveryIfMissing(
        _ delivery: MascotDeliveryResponse?,
        config: MaskoAnimationConfig,
        source: MascotDeliverySource,
        library: MascotDeliveryLibrary = .shared
    ) {
        guard delivery != nil, !library.hasDelivery(for: config) else { return }
        rememberDelivery(delivery, config: config, source: source, library: library)
    }

    static func shouldApplyMarketplaceUpdate(
        local mascot: SavedMascot,
        localVersion: Int,
        fresh: MarketplaceConfigResponse,
        shouldReplaceListing: Bool
    ) -> Bool {
        if shouldReplaceListing {
            return true
        }
        if fresh.mascotVersion > localVersion {
            return true
        }
        if let freshHash = fresh.marketplaceReleaseContentHash,
           mascot.marketplaceReleaseContentHash != freshHash {
            return true
        }
        if mascot.config.presentation?.naturalFacing == nil,
           fresh.playableConfig?.presentation?.naturalFacing != nil {
            return true
        }
        return false
    }

    /// Drop a marketplace mascot whose ownership the server rejected with
    /// HTTP 402 (refund, revocation, or a withdrawn default grant). Delisted
    /// listings never reach this path: the config route answers those with
    /// 404 or listing_replaced, never 402, so owners keep mascots whose
    /// listing merely left the marketplace. The next
    /// `reconcileActiveMascotAfterLibrarySync` pass repairs the active
    /// mascot if the removed one was showing.
    func removeRevokedMarketplaceMascot(id: UUID) {
        guard let mascot = mascots.first(where: { $0.id == id }),
              mascot.isMarketplaceMascot else { return }
        mascots.removeAll { $0.id == id }
        persist()
        print(
            "[MascotStore] removed revoked marketplace mascot name=\(mascot.name) slug=\(mascot.templateSlug ?? "nil") listing_id=\(mascot.listingId ?? "nil")"
        )
        AnalyticsService.shared.track(.mascotRemoved, properties: [
            "reason": "revoked",
            "mascot_slug": mascot.templateSlug ?? "",
            "listing_id": mascot.listingId ?? "",
        ])
    }

    // MARK: - General Management

    func remove(id: UUID) {
        mascots.removeAll { $0.id == id }
        persist()
    }
}
