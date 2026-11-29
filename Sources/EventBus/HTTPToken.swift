import Foundation
import Security

/// Authentication token for every write route served by ``LocalServer``:
/// `/hook`, `/v1/debug/*`, `/v1/hermes/*`, `/v1/opencode/*` and the DEBUG
/// dev mascot routes. Only `GET /health` is open.
///
/// # Why
///
/// ``LocalServer`` listens only on `127.0.0.1`, but a loopback port is
/// still reachable by any website the person has open: a page can send a
/// no-cors `text/plain` POST to `127.0.0.1:<port>` without a preflight.
/// Requiring `Authorization: Bearer <token>` forces a CORS preflight that
/// Masko never answers, so pages cannot inject agent events or fake
/// permission prompts. The token does not protect against other programs
/// running as the same user: they can read the 0600 token file.
///
/// # Storage
///
/// Release builds keep the token in the Keychain
/// (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), DEBUG builds in
/// `UserDefaults.standard` (ad-hoc signed `swift build` binaries change
/// identity on every rebuild, which makes the Keychain prompt). Local
/// clients (hook-sender, the Hermes plugin, the OpenCode plugin and the dev
/// scripts) read the mirror at ``HTTPTokenFile/path``, which the app writes
/// at every launch.
///
/// # Rotation
///
/// The token is generated once and kept. ``regenerate()`` replaces it and
/// rewrites the token file, so local clients pick the new value up on
/// their next request.
enum HTTPToken {
    private static let service = "com.masko.agent.event-bus"
    private static let account = "http-api-token"

    /// What a read of the backing store returned.
    enum StoreRead: Equatable {
        case found(String)
        /// Nothing stored yet: the only case that may create a new token.
        case notFound
        /// The store could not be read (for example a Keychain that is not
        /// unlocked yet). A stored token may exist, so never replace it.
        case failed(OSStatus)
    }

    /// How ``current`` settles on a token.
    struct Resolution: Equatable {
        let token: String
        /// True when the token must be written to the backing store.
        let persist: Bool
    }

    /// Return the current token, generating one only when none is stored.
    /// Cached after the first read so hot-path requests never touch the
    /// Keychain.
    static var current: String {
        lock.lock()
        defer { lock.unlock() }
        if let cached = _cached { return cached }
        let resolution = resolve(
            stored: readToken(),
            mirrored: HTTPTokenFile.read(),
            generate: generate
        )
        if resolution.persist {
            writeToken(resolution.token)
        }
        _cached = resolution.token
        return resolution.token
    }

    /// Decide which token to use from what the store and the file mirror
    /// hold. A failed store read never creates or persists a token: it
    /// falls back to the mirror, which holds the value last read from the
    /// store, and only without a mirror uses a token for this process alone,
    /// so a transient Keychain error cannot overwrite the stored token and
    /// break every local client.
    static func resolve(
        stored: StoreRead,
        mirrored: String?,
        generate: () -> String
    ) -> Resolution {
        switch stored {
        case .found(let token):
            return Resolution(token: token, persist: false)
        case .notFound:
            return Resolution(token: generate(), persist: true)
        case .failed(let status):
            print("[masko-agent] HTTPToken store read failed: OSStatus \(status). Keeping the stored token.")
            if let mirrored {
                return Resolution(token: mirrored, persist: false)
            }
            return Resolution(token: generate(), persist: false)
        }
    }

    /// Generate a new token, overwrite the stored one and rewrite the token
    /// file so local clients follow.
    @discardableResult
    static func regenerate() -> String {
        let fresh = generate()
        lock.lock()
        writeToken(fresh)
        _cached = fresh
        lock.unlock()
        try? HTTPTokenFile.write(fresh)
        return fresh
    }

    /// Validate an `Authorization` header value. Accepts `Bearer <token>`.
    static func validate(authorizationHeader header: String?) -> Bool {
        guard let header else { return false }
        let expected = "Bearer \(current)"
        // Constant-time compare to avoid timing side-channels.
        guard header.utf8.count == expected.utf8.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(header.utf8, expected.utf8) { diff |= a ^ b }
        return diff == 0
    }

    // MARK: - Private

    private static let lock = NSLock()
    private static var _cached: String?

    private static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed: \(status)")
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
    }

    private static func readToken() -> StoreRead {
        #if DEBUG
        if let token = UserDefaults.standard.string(forKey: debugKey), !token.isEmpty {
            return .found(token)
        }
        return .notFound
        #else
        return readFromKeychain()
        #endif
    }

    private static func writeToken(_ token: String) {
        #if DEBUG
        UserDefaults.standard.set(token, forKey: debugKey)
        #else
        writeToKeychain(token)
        #endif
    }

    private static let debugKey = "debug-http-api-token"

    private static func keychainQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    /// Readable after the first unlock since boot, never synced or
    /// restored to another Mac. `WhenUnlocked` would fail the first request
    /// that arrives while the screen is locked.
    private static let keychainAccessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    private static func readFromKeychain() -> StoreRead {
        var query = keychainQuery()
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let attributes = result as? [String: Any],
                  let data = attributes[kSecValueData as String] as? Data,
                  let token = String(data: data, encoding: .utf8),
                  !token.isEmpty else {
                return .failed(errSecDecode)
            }
            let accessible = attributes[kSecAttrAccessible as String] as? String
            if accessible != keychainAccessibility as String {
                migrateKeychainAccessibility()
            }
            return .found(token)
        case errSecItemNotFound:
            return .notFound
        default:
            return .failed(status)
        }
    }

    /// Items written by 0.40.1 and earlier used the default accessibility,
    /// which allows iCloud Keychain sync. Move them to this-device-only.
    private static func migrateKeychainAccessibility() {
        let status = SecItemUpdate(
            keychainQuery() as CFDictionary,
            [kSecAttrAccessible as String: keychainAccessibility] as CFDictionary
        )
        if status != errSecSuccess {
            print("[masko-agent] HTTPToken accessibility update failed: OSStatus \(status)")
        }
    }

    private static func writeToKeychain(_ token: String) {
        let data = Data(token.utf8)
        let query = keychainQuery()

        // Try update first, fall back to add. Failures are logged so a token
        // that is not persisted is visible before the next launch replaces it.
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [
                kSecValueData as String: data,
                kSecAttrAccessible as String: keychainAccessibility
            ] as CFDictionary
        )
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = keychainAccessibility
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus != errSecSuccess {
                print("[masko-agent] HTTPToken SecItemAdd failed: OSStatus \(addStatus)")
            }
        default:
            print("[masko-agent] HTTPToken SecItemUpdate failed: OSStatus \(updateStatus)")
        }
    }
}

/// The token mirror local clients read: `~/.masko-agent/http-api-token`,
/// mode 0600 in a 0700 directory. hook-sender, the Hermes plugin and the
/// OpenCode plugin all read this one file (or `MASKO_AGENT_API_TOKEN`).
///
/// Performance: one small file write at launch and on regeneration; reads
/// only at launch and in diagnostics.
enum HTTPTokenFile {
    static var directory: URL {
        #if DEBUG
        if let directoryOverrideForTesting { return directoryOverrideForTesting }
        #endif
        if NSClassFromString("XCTest") != nil {
            // Tests never write to the real home folder.
            return FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "masko-agent-tests-\(ProcessInfo.processInfo.processIdentifier)",
                    isDirectory: true
                )
                .appendingPathComponent(".masko-agent", isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".masko-agent", isDirectory: true)
    }

    static var url: URL { directory.appendingPathComponent("http-api-token") }
    static var path: String { url.path }

    /// The token stored in the file, or nil when the file is missing, empty,
    /// or not a plain file.
    static func read() -> String? {
        guard let data = AgentFileAccess.readNoFollow(url, maxBytes: 4_096),
              let raw = String(data: data, encoding: .utf8) else { return nil }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    /// True when the file holds the token the server accepts.
    static func isCurrent() -> Bool {
        read() == HTTPToken.current
    }

    /// Write the current token. Called at every launch before the local
    /// server starts, so clients updated from older releases find it.
    static func writeCurrent() throws {
        try write(HTTPToken.current)
    }

    static func write(_ token: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        if read() == token, filePermissions() == 0o600 { return }
        // Write to a private temp file first so the token is never readable
        // by others, even for a moment, then rename over the old file.
        let temp = directory.appendingPathComponent(".http-api-token.\(UUID().uuidString)")
        guard fm.createFile(
            atPath: temp.path,
            contents: Data((token + "\n").utf8),
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temp.path, url.path) == 0 else {
            let code = errno
            try? fm.removeItem(at: temp)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    static func filePermissions() -> Int? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Int(info.st_mode & 0o777)
    }

    /// Doctor check: local clients can only reach Masko with this file.
    static func verify() -> HookInstaller.Check {
        let current = isCurrent()
        return HookInstaller.Check(
            id: "http_token_file",
            name: "Agent key for Masko",
            status: current ? .ok : .error,
            message: current
                ? "Up to date"
                : "Missing or old, so agents cannot reach Masko. Repair renews it.",
            canAutoFix: true
        )
    }

    #if DEBUG
    static var directoryOverrideForTesting: URL?
    #endif
}
