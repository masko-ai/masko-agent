import Foundation

/// The mascot Masko Agent starts with when this Mac has none: Ko, with no
/// sign-in, from Ko's public link (the public release of Ko's canvas). The
/// marketplace is retired, so there is no other route: when the link fails,
/// nothing is installed and the next library poll tries again.
///
/// Ko's canvas exists only in production, so the link is always read from
/// masko.ai, also by a dev build that talks to a local server. A public
/// release needs no account, so that never sends anything private.
///
/// Performance: two public GETs (player delivery and config), then one
/// first-loop download, only while the library has no mascot (first launch,
/// or an account with none yet).
struct DefaultMascotService {
    /// Ko's canvas. A debug build can name another public canvas with
    /// MASKO_AGENT_DEFAULT_CANVAS_ID, to test a first launch on a local
    /// server, which has no Ko.
    static var koPublicCanvasId: String {
        #if DEBUG
        if let id = ProcessInfo.processInfo.environment["MASKO_AGENT_DEFAULT_CANVAS_ID"], !id.isEmpty { return id }
        #endif
        return KoMascotIdentity.productionPublicCanvasId
    }
    static let publicReleaseBaseURL = Constants.publicReleaseBaseURL

    var baseURL: String = Self.publicReleaseBaseURL
    var fetchPublicRelease: (_ canvasId: String, _ baseURL: String) async -> PublicCanvasReleaseOutcome = {
        await PublicCanvasReleaseClient.fetch(canvasId: $0, baseURL: $1)
    }

    /// Ko's public release, or nil when the link could not deliver it.
    func fetchDefaultMascot() async -> PublicCanvasRelease? {
        switch await fetchPublicRelease(Self.koPublicCanvasId, baseURL) {
        case .success(let release):
            return release
        case .notFound:
            print("[masko-agent] default mascot: Ko has no public release")
        case .other, .transport:
            print("[masko-agent] default mascot: Ko's public link failed")
        }
        return nil
    }
}
