import CryptoKit
import Foundation
import IOKit

/// This install's free token, with no account: asked from masko.ai at first
/// use, kept in `~/.masko-agent/install-token` (owner-only), and sent with
/// every call to masko.ai (mascot downloads, heartbeat, relay), so
/// it is the one identifier of this running Masko Agent.
///
/// One token per running app: the file also records which Mac and which app
/// it was issued to. A copy that reaches another Mac (Migration Assistant, a
/// restored backup) or another build of the app is ignored there, and that
/// copy asks for its own token. Builds other than the release app keep their
/// own file, so a dev build never shares or replaces the real one. A one-time
/// claim code from a signed-in Masko MCP links this install to that account.
///
/// Performance: one small POST per install, ever (and again only if masko.ai
/// stops knowing the token). Every other call reads the cached value.
enum AgentInstallToken {
    /// The header masko.ai reads the token from.
    static let header = "X-Masko-Install"
    /// masko.ai sets it on a 401 that is about the token itself.
    static let requiredHeader = "X-Masko-Install-Required"

    private static let lock = NSLock()
    private static var cached: String?
    private static var pending: Task<String?, Never>?

    static let releaseBundleId = "com.masko.agent"

    static var fileURL: URL {
        let bundle = Bundle.main.bundleIdentifier ?? releaseBundleId
        let name = bundle == releaseBundleId ? "install-token" : "install-token-\(bundle)"
        // Tests never read or write the person's real token file.
        let home = NSClassFromString("XCTest") != nil
            ? FileManager.default.temporaryDirectory
                .appendingPathComponent("masko-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            : FileManager.default.homeDirectoryForCurrentUser
        return home
            .appendingPathComponent(".masko-agent", isDirectory: true)
            .appendingPathComponent(name)
    }

    /// Who the token belongs to: a hash of this Mac's hardware id and this
    /// app's bundle id. The hardware id itself never leaves the Mac; the hash
    /// is sent when asking for a token, so masko.ai knows a new install of
    /// the same Mac.
    static let owner: String = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let uuid = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String ?? "unknown-mac"
        let bundle = Bundle.main.bundleIdentifier ?? releaseBundleId
        let digest = SHA256.hash(data: Data("\(uuid)|\(bundle)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }()

    /// The token, asked for once when there is none. Nil when masko.ai cannot
    /// be reached: downloads then go without it and are answered 401.
    static func current(session: URLSession = .shared) async -> String? {
        let task: Task<String?, Never> = lock.withLock {
            if let cached { return Task { cached } }
            if let stored = readStored() {
                cached = stored
                return Task { stored }
            }
            if let pending { return pending }
            let task = Task { await request(session: session) }
            pending = task
            return task
        }
        return await task.value
    }

    /// masko.ai no longer knows `rejected` (revoked, or another server): drop
    /// it so the next call asks for a new one. Only that token: when several
    /// calls are refused at once, a late one must not drop the new token an
    /// earlier one already got, or every refusal would issue another install.
    static func forget(_ rejected: String) {
        lock.withLock {
            guard (cached ?? readStored()) == rejected else { return }
            cached = nil
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    #if DEBUG
    /// Tests use a fixed token instead of the real file and masko.ai.
    static func useForTesting(_ token: String?) {
        lock.withLock {
            cached = token
            pending = nil
        }
    }
    #endif

    /// Link this install to the account behind a one-time claim code. Best
    /// effort: a failed claim only leaves the install unlinked.
    @discardableResult
    static func claim(_ code: String, session: URLSession = .shared) async -> Bool {
        guard let token = await current(session: session),
              let url = URL(string: Constants.agentServiceBaseURL + "/api/agent/installs/claim") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: header)
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["code": code])
        let status = (try? await session.data(for: request)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
        print("[masko-agent] install claim answered HTTP \(status ?? -1)")
        return status == 200
    }

    /// The stored token when it was issued to this Mac and this app. A file
    /// from before owners were recorded is adopted once and rewritten.
    private static func readStored() -> String? {
        guard let raw = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        guard let token = token(fromFile: raw, owner: owner) else { return nil }
        if raw.split(separator: "\n").count < 2 { store(token) }
        return token
    }

    /// The token in a token file's text, if `owner` may use it.
    static func token(fromFile raw: String, owner: String) -> String? {
        let lines = raw.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let token = lines.first, isToken(token) else { return nil }
        if lines.count > 1, lines[1] != owner {
            print("[masko-agent] install token belongs to another Mac or app; asking for a new one")
            return nil
        }
        return token
    }

    static func isToken(_ value: String) -> Bool {
        value.hasPrefix("mai_") && (40...80).contains(value.count)
            && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    private static func request(session: URLSession) async -> String? {
        defer { lock.withLock { pending = nil } }
        guard let url = URL(string: Constants.agentServiceBaseURL + "/api/agent/installs") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        // `owner` (the hash, never the hardware id) lets masko.ai hand this
        // Mac's earlier install over to the new one: its paired agents keep
        // working after a lost token.
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "app_version": version ?? "dev",
            "os_version": ProcessInfo.processInfo.operatingSystemVersionString,
            "owner": owner
        ])
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 201,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let body = json["data"] as? [String: Any],
              let token = body["token"] as? String, isToken(token) else {
            print("[masko-agent] install token not issued")
            return nil
        }
        store(token)
        lock.withLock { cached = token }
        if let installId = body["install_id"] as? String {
            AnalyticsService.shared.setAgentInstallId(installId)
        }
        return token
    }

    private static func store(_ token: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: fileURL.path, contents: Data("\(token)\n\(owner)\n".utf8), attributes: [.posixPermissions: 0o600])
    }
}
