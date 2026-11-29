import Foundation

/// Who this app is on disk, in the Keychain, in defaults and in analytics.
///
/// Masko Agent is a separate app from Masko for Mac (`com.masko.desktop`)
/// and both can be installed on the same Mac. Every name below is distinct
/// from Masko for Mac's so the two never read, overwrite or delete each
/// other's files, hooks, plugins, tokens or settings. Change a value here
/// only together with `Info.plist`, `Sources/HookSender/main.swift` (a
/// separate target that cannot import this file), the bundled plugins in
/// `Sources/Resources` and the scripts.
enum AppIdentity {
    static let productName = "Masko Agent"
    static let releaseBundleIdentifier = "com.masko.agent"
    static let developmentBundleIdentifier = "com.masko.agent.dev"

    /// Masko for Mac, the other app. Only read to stay out of its way.
    static let maskoForMacBundleIdentifier = "com.masko.desktop"

    /// The bundle id the app runs under. A `swift run` binary has none, so
    /// it falls back to the release id.
    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? releaseBundleIdentifier
    }

    /// Prefix for queue labels, log subsystems and Keychain services.
    static let reverseDomain = "com.masko.agent"

    /// `~/.masko-agent`: port file, port owner, API token, hooks, logs.
    static let dataDirectoryName = ".masko-agent"
    /// `~/Library/Application Support/masko-agent` and
    /// `~/Library/Caches/masko-agent`.
    static let supportDirectoryName = "masko-agent"

    /// Prefix of every environment variable the app, hook-sender and the
    /// plugins read (`MASKO_AGENT_API_TOKEN`, `MASKO_AGENT_PORT`, ...).
    static let environmentPrefix = "MASKO_AGENT_"

    /// Sent as `product` on every analytics event. Masko for Mac shares the
    /// PostHog project, so this is how its events and ours are told apart.
    static let analyticsProduct = "masko_agent"

    /// Tag on log lines.
    static let logTag = "[masko-agent]"

    static var dataDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(dataDirectoryName, isDirectory: true)
    }

    static var dataDirectoryPath: String { dataDirectory.path }

    static var hooksDirectoryPath: String {
        dataDirectory.appendingPathComponent("hooks", isDirectory: true).path
    }
}
