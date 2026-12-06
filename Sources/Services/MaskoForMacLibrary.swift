import Foundation

/// The mascots Masko for Mac left on this Mac, for a person who moves to
/// Masko Agent. Read once, at Masko Agent's first launch, and only read:
/// nothing of Masko for Mac's is changed, moved or deleted, and its sign-in
/// stays where it is.
///
/// Both apps save mascots in the same format and name cached clips the same
/// way (`VideoCache.cacheKey`), so a saved mascot and its clip files can be
/// copied as they are. A copied mascot plays the clips that were on this
/// Mac. Its account links expire, and Masko Agent has no account to renew
/// them, so a clip that was never downloaded stays missing.
struct MaskoForMacLibrary {
    /// What the person had: the mascots worth keeping, and the one on screen.
    struct Found {
        let mascots: [SavedMascot]
        let activeMascotId: UUID?
    }

    /// What Masko for Mac's last version leaves when it hands this Mac over
    /// to Masko Agent (`handover.json` in its support folder): the agents
    /// the person had connected there, by Masko Agent's ids.
    struct Handover: Codable, Equatable {
        let agents: [String]
    }

    /// Animations of Ko as Masko for Mac shipped him last. A Ko with more
    /// has animations its owner added.
    static let stockKoAnimations = 119

    /// How many mascots move over at most. Change mascot shows them all as
    /// chips, so a library of dozens is cut to the most recent ones.
    static let limit = 12

    var supportDirectory: URL
    var clipDirectory: URL
    /// Masko for Mac's settings: its signed-in account and active mascot.
    var settings: UserDefaults?

    static var onThisMac: MaskoForMacLibrary {
        let fm = FileManager.default
        return MaskoForMacLibrary(
            supportDirectory: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("masko-desktop", isDirectory: true),
            clipDirectory: fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("masko-desktop/videos", isDirectory: true),
            settings: UserDefaults(suiteName: "com.masko.desktop")
        )
    }

    /// The account whose library moves over: the one signed in to Masko for
    /// Mac. Signed out (a sign-in that expired, say) with no signed-out
    /// library, the account that saved mascots here last, so an expired
    /// sign-in does not cost the person their mascots.
    func libraryAccount() -> String? {
        if let signedIn = settings?.string(forKey: "auth_user_id"), !signedIn.isEmpty { return signedIn }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: supportDirectory.appendingPathComponent("mascots.json").path) else { return nil }
        let folders = (try? fm.contentsOfDirectory(at: supportDirectory, includingPropertiesForKeys: nil)) ?? []
        return folders
            .filter { UUID(uuidString: $0.lastPathComponent) != nil }
            .compactMap { folder -> (String, Date)? in
                let file = folder.appendingPathComponent("mascots.json")
                guard let saved = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else {
                    return nil
                }
                return (folder.lastPathComponent, saved)
            }
            .max { $0.1 < $1.1 }?
            .0
    }

    /// The library of `libraryAccount`, or the signed-out one. Nil when
    /// Masko for Mac never saved a mascot here.
    /// Performance: one folder listing, one file read and decode, off the
    /// main thread.
    func read() -> Found? {
        let userId = libraryAccount()
        let folder = userId.map { supportDirectory.appendingPathComponent($0, isDirectory: true) }
            ?? supportDirectory
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("mascots.json")),
              let saved = try? JSONDecoder().decode([SavedMascot].self, from: data) else { return nil }
        let activeKey = userId.map { "activeMascotId.\($0)" } ?? "activeMascotId"
        let activeId = settings?.string(forKey: activeKey).flatMap(UUID.init(uuidString:))
        let mascots = Self.selection(from: saved, activeId: activeId)
        return Found(
            mascots: mascots,
            activeMascotId: mascots.contains { $0.id == activeId } ? activeId : nil
        )
    }

    /// The agent sessions Masko for Mac listed when it quit: the ones it
    /// saved as active for the signed-in account (or signed out). Both apps
    /// save sessions in the same format. Empty when it saved none.
    func readOpenSessions() -> [AgentSession] {
        let signedIn = settings?.string(forKey: "auth_user_id").flatMap { $0.isEmpty ? nil : $0 }
        let folder = signedIn.map { supportDirectory.appendingPathComponent($0, isDirectory: true) }
            ?? supportDirectory
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("sessions.json")),
              let saved = try? JSONDecoder().decode([AgentSession].self, from: data) else { return [] }
        return saved.filter { $0.status == .active }
    }

    /// The hand-over Masko for Mac's last version left, or nil when this
    /// person was not switched by it.
    func readHandover() -> Handover? {
        guard let data = try? Data(contentsOf: supportDirectory.appendingPathComponent("handover.json")) else {
            return nil
        }
        return try? JSONDecoder().decode(Handover.self, from: data)
    }

    /// Ko as Masko for Mac shipped it. Masko Agent brings its own Ko, so
    /// this one stays behind. A Ko the person made theirs moves over: one
    /// they renamed (a pirate Ko, say), or one they gave more animations.
    static func isPlainKo(_ mascot: SavedMascot) -> Bool {
        guard KoMascotIdentity.matches(
            listingId: mascot.sourceListingId ?? mascot.listingId,
            slug: mascot.templateSlug,
            publicCanvasId: mascot.publicCanvasId
        ) else { return false }
        guard mascot.isOwnerMascot else { return true }
        return mascot.name.hasPrefix("Ko") && mascot.config.edges.count <= stockKoAnimations
    }

    /// The mascots that move over: library mascots except plain Ko, the one
    /// on screen first, then the most recently installed. Pure.
    static func selection(from saved: [SavedMascot], activeId: UUID?, limit: Int = limit) -> [SavedMascot] {
        saved
            .filter { $0.isAllowedLibraryMascot && !$0.isDevMascot && !isPlainKo($0) }
            .sorted { first, second in
                if (first.id == activeId) != (second.id == activeId) { return first.id == activeId }
                return (first.versionInstalledAt ?? first.addedAt) > (second.versionInstalledAt ?? second.addedAt)
            }
            .prefix(limit)
            .map { $0 }
    }

    /// Copies the clip files of `mascots` into Masko Agent's clip folder.
    /// A file already there is kept. Returns how many of the mascots' clips
    /// are now on this Mac for Masko Agent, and how many are missing.
    /// Performance: one file copy per clip (a clone on APFS), off the main
    /// thread, once.
    func copyClips(of mascots: [SavedMascot], into destination: URL) -> (present: Int, missing: Int) {
        let fm = FileManager.default
        try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
        var present = 0
        var missing = 0
        for key in VideoCache.referencedCacheKeys(in: mascots.flatMap { $0.config.edges.map(\.videos) }) {
            let target = destination.appendingPathComponent(key)
            if fm.fileExists(atPath: target.path) {
                present += 1
            } else if (try? fm.copyItem(at: clipDirectory.appendingPathComponent(key), to: target)) != nil {
                present += 1
            } else {
                missing += 1
            }
        }
        return (present, missing)
    }

    /// Copies the clips of `mascots` and keeps the mascots that can play: a
    /// mascot with no clip on this Mac was never shown here, and Masko
    /// Agent could not download its clips, so it stays behind.
    func copyPlayable(
        _ mascots: [SavedMascot],
        into destination: URL
    ) -> (mascots: [SavedMascot], present: Int, missing: Int) {
        var playable: [SavedMascot] = []
        var present = 0
        var missing = 0
        for mascot in mascots {
            let clips = copyClips(of: [mascot], into: destination)
            guard clips.present > 0 else { continue }
            playable.append(mascot)
            present += clips.present
            missing += clips.missing
        }
        return (playable, present, missing)
    }
}
