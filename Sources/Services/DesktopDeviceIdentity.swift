import Foundation

/// Stable identity for account pairing and device-scoped installation state.
/// It is intentionally separate from analytics identity, which users and
/// developers may reset without creating a different physical Desktop.
final class DesktopDeviceIdentity {
    static let shared = DesktopDeviceIdentity()
    static let requestHeader = "X-Masko-Device-ID"

    private static let defaultsKey = "masko.desktop.device-id"

    let id: String

    private init() {
        id = Self.loadOrCreate(
            in: URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent(".masko-agent", isDirectory: true)
        )
    }

    static func loadOrCreate(
        in directory: URL,
        fileManager: FileManager = .default,
        defaults: UserDefaults = .standard,
        defaultsKey: String = defaultsKey
    ) -> String {
        let identityURL = directory.appendingPathComponent("desktop-device-id")
        let legacyAnalyticsURL = directory.appendingPathComponent("device-id")

        if let existing = validIdentity(at: identityURL, fileManager: fileManager) {
            return existing
        }

        let identity = validIdentity(at: legacyAnalyticsURL, fileManager: fileManager)
            ?? validIdentity(defaults.string(forKey: defaultsKey))
            ?? UUID().uuidString

        if persist(identity, at: identityURL, fileManager: fileManager) {
            defaults.set(identity, forKey: defaultsKey)
            return identity
        }

        defaults.set(identity, forKey: defaultsKey)
        if validIdentity(defaults.string(forKey: defaultsKey)) == identity {
            return identity
        }

        preconditionFailure("Desktop device identity could not be persisted")
    }

    private static func persist(
        _ identity: String,
        at url: URL,
        fileManager: FileManager
    ) -> Bool {
        do {
            try fileManager.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(identity.utf8).write(to: url, options: .atomic)
            try fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: url.path
            )
            return validIdentity(at: url, fileManager: fileManager) == identity
        } catch {
            return false
        }
    }

    private static func validIdentity(
        at url: URL,
        fileManager: FileManager
    ) -> String? {
        guard let data = fileManager.contents(atPath: url.path),
              let stored = String(data: data, encoding: .utf8) else {
            return nil
        }
        return validIdentity(stored)
    }

    private static func validIdentity(_ stored: String?) -> String? {
        guard let stored else { return nil }
        let value = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        return UUID(uuidString: value) == nil ? nil : value
    }
}
