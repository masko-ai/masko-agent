import Foundation

/// File persistence for ~/Library/Application Support/masko-agent/
///
/// # Scope
///
/// Data is split two ways:
///
/// - **Machine-scoped** (root folder): overlay position, update channel,
///   `hasSeenMascotIntro`, any preference tied to the Mac rather than the
///   account.
/// - **User-scoped** (`{userId}/` subfolder): account-owned data —
///   notifications, token ledger, mascot collection, Codex file offsets,
///   profile cache. These follow the user when they sign in on another Mac.
///
/// # Migration
///
/// Before the first sign-in, account-owned data can live at the root. On
/// sign-in, `AppDatabase.transferAnonymousAccountRows(from:)` copies the
/// anonymous database rows into `{userId}/`. After that, signed-in reads and
/// writes never touch root account files again.
///
/// During XCTest runs the base dir is redirected to an isolated
/// subdirectory of the OS temp dir, so tests never leak state into
/// the user's real app-support folder.
enum LocalStorage {

    /// The machine-scoped root. Stable across sign-ins. Hosts preferences
    /// that belong to this Mac, not this user.
    static let appSupportDir: URL = {
        let base: URL
        if NSClassFromString("XCTest") != nil {
            base = FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "masko-tests-\(ProcessInfo.processInfo.processIdentifier)",
                    isDirectory: true
                )
        } else {
            base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        }
        let dir = base.appendingPathComponent(AppIdentity.supportDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Directory for account-owned data. Returns the user's subfolder when
    /// `userId` is provided, otherwise the machine root (pre-sign-in only).
    static func userScopedDir(for userId: String?) -> URL {
        guard let userId, !userId.isEmpty else { return appSupportDir }
        let dir = appSupportDir.appendingPathComponent(userId, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Every account folder under `root`: the directories named by a user id.
    static func accountFolders(in root: URL, fileManager: FileManager = .default) -> [URL] {
        (try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ))?.filter { url in
            UUID(uuidString: url.lastPathComponent) != nil
                && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        } ?? []
    }

    /// Files that should live under `{userId}/` once a user is signed in.
    /// Anything not listed here stays at the root (machine-scoped).
    static let userScopedFilenames: [String] = [
        "masko.db", "masko.db-wal", "masko.db-shm",
        "mascots.json", "sessions.json",
    ]

    private static let databaseFilenames: Set<String> = [
        "masko.db", "masko.db-wal", "masko.db-shm",
    ]

    private static var jsonUserScopedFilenames: [String] {
        userScopedFilenames.filter { !databaseFilenames.contains($0) }
    }

    static func migrateRootJSONFilesToUserFolderIfNeeded(userId: String) {
        let dest = userScopedDir(for: userId)
        let fm = FileManager.default
        var moved = 0

        for name in jsonUserScopedFilenames {
            let src = appSupportDir.appendingPathComponent(name)
            let dst = dest.appendingPathComponent(name)
            guard fm.fileExists(atPath: src.path),
                  !fm.fileExists(atPath: dst.path) else { continue }
            do {
                try fm.moveItem(at: src, to: dst)
                moved += 1
            } catch {
                print("[LocalStorage] migrate \(name) failed: \(error)")
            }
        }

        cleanupRootUserScopedFiles(named: jsonUserScopedFilenames)

        if moved > 0 {
            print("[LocalStorage] migrated \(moved) JSON file(s) to \(userId)/ subfolder")
        }
    }

    private static func cleanupRootUserScopedFiles(named filenames: [String]) {
        let fm = FileManager.default
        for name in filenames {
            let src = appSupportDir.appendingPathComponent(name)
            guard fm.fileExists(atPath: src.path) else { continue }
            do {
                try fm.removeItem(at: src)
            } catch {
                print("[LocalStorage] cleanup root \(name) failed: \(error)")
            }
        }
    }

    // MARK: - User-scoped JSON read/write
    //
    // Signed-in reads/writes use `{userId}/` only. Root is used only when
    // there is no signed-in user (pre-sign-in upgrade path).

    /// Current signed-in user id. Read via `UserDefaults.app` so the
    /// lookup is consistent whether the app runs from the packaged `.app`
    /// or from `swift run masko`. Key matches `AuthService.UDKeys.userId`.
    static var currentUserId: String? {
        let id = UserDefaults.app.string(forKey: "auth_user_id")
        return (id?.isEmpty == false) ? id : nil
    }

    static func save<T: Encodable>(_ value: T, to filename: String, userId: String? = nil) {
        let scopedUserId = userId ?? currentUserId
        if let scopedUserId, !scopedUserId.isEmpty {
            migrateRootJSONFilesToUserFolderIfNeeded(userId: scopedUserId)
        }
        let url = userScopedDir(for: scopedUserId).appendingPathComponent(filename)
        do {
            let data = try JSONEncoder().encode(value)
            try data.write(to: url, options: .atomic)
        } catch {
            print("[masko-agent] Failed to save \(filename): \(error)")
        }
    }

    static func load<T: Decodable>(_ type: T.Type, from filename: String, userId: String? = nil) -> T? {
        let scopedUserId = userId ?? currentUserId
        let url: URL
        if let scopedUserId, !scopedUserId.isEmpty {
            migrateRootJSONFilesToUserFolderIfNeeded(userId: scopedUserId)
            url = userScopedDir(for: scopedUserId).appendingPathComponent(filename)
        } else {
            url = appSupportDir.appendingPathComponent(filename)
        }

        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            print("[masko-agent] Failed to load \(filename): \(error)")
            return nil
        }
    }
}
