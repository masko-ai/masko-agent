import Foundation

/// A link an agent gives to add a mascot: what `add_mascot` accepts.
///
/// - A public canvas link, `…/v1/public/canvases/{id}/delivery`, or a bare
///   canvas id: the canvas's public release, permanent links, no key.
/// - A private app link, `…/v1/canvases/{id}/delivery?key=masko_app_…`: the
///   canvas's latest release with signed file links that expire. The key
///   is an app key, made to be shipped inside an app, and only reads its
///   mascot's released canvases. Signed links are renewed by fetching the
///   same link again, so the whole link is kept.
///
/// Only Masko hosts (and loopback, for a local Masko) are accepted: the app
/// fetches the link itself, so an agent must not be able to point it at an
/// arbitrary host, and an app key must only ever be sent to Masko.
/// A public link is always read from `Constants.publicReleaseBaseURL`
/// (masko.ai), whatever host it names: public releases are made in
/// production, and a dev build must still play them.
enum MascotReleaseLink: Equatable, Sendable {
    case publicCanvas(canvasId: String)
    /// `link` is the link as given, key included, without `target` and
    /// `formats` (the app adds its own).
    case appLink(canvasId: String, link: URL)

    var canvasId: String {
        switch self {
        case let .publicCanvas(canvasId), let .appLink(canvasId, _):
            return canvasId
        }
    }

    enum ParseError: Error, Equatable, LocalizedError {
        case empty
        case notALink
        case hostNotAllowed(String)
        case notADeliveryLink
        case missingKey

        var errorDescription: String? {
            switch self {
            case .empty:
                return "The link is empty."
            case .notALink:
                return "This is not a Masko canvas link or canvas id."
            case let .hostNotAllowed(host):
                return "\(host) is not a Masko address. Use the link Masko gave for the release."
            case .notADeliveryLink:
                return "Expected a canvas delivery link: …/v1/public/canvases/{id}/delivery, or …/v1/canvases/{id}/delivery?key=masko_app_…"
            case .missingKey:
                return "This private link has no app key. Add ?key=masko_app_… (from release_canvas or get_release_delivery), or use the public link."
            }
        }
    }

    static func parse(_ raw: String) -> Result<MascotReleaseLink, ParseError> {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return .failure(.empty) }
        if !value.contains("/"), isCanvasId(value) {
            return .success(.publicCanvas(canvasId: value))
        }
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return .failure(.notALink)
        }
        guard isAllowed(scheme: scheme, host: host) else {
            return .failure(.hostNotAllowed(host))
        }

        // `/api/v1/...` on masko.ai, `/v1/...` on api.masko.ai.
        let parts = components.path.split(separator: "/").map(String.init)
        guard let v1 = parts.firstIndex(of: "v1") else { return .failure(.notADeliveryLink) }
        let rest = Array(parts[(v1 + 1)...])

        if rest.count == 4, rest[0] == "public", rest[1] == "canvases", rest[3] == "delivery",
           isCanvasId(rest[2]) {
            return .success(.publicCanvas(canvasId: rest[2]))
        }
        guard rest.count == 3, rest[0] == "canvases", rest[2] == "delivery", isCanvasId(rest[1]) else {
            return .failure(.notADeliveryLink)
        }
        let items = components.queryItems ?? []
        guard let key = items.first(where: { $0.name == "key" })?.value,
              key.hasPrefix("masko_app_") else {
            return .failure(.missingKey)
        }
        var cleaned = components
        cleaned.scheme = scheme
        cleaned.host = host
        cleaned.fragment = nil
        // The claim code is used once when the link is added, never kept.
        let kept = items.filter { $0.name != "target" && $0.name != "formats" && $0.name != "claim" && $0.name != "include" }
        cleaned.queryItems = kept.isEmpty ? nil : kept
        guard let link = cleaned.url else { return .failure(.notALink) }
        return .success(.appLink(canvasId: rest[1], link: link))
    }

    /// The link the app fetches: the player's AV1 delivery, or the HEVC one
    /// the saved config is made from. Pure.
    static func deliveryURL(appLink: URL, av1: Bool) -> URL? {
        guard var components = URLComponents(url: appLink, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var items = (components.queryItems ?? []).filter { $0.name != "target" && $0.name != "formats" && $0.name != "include" }
        // `apple` is the target the route knows; `macos` is answered with 400.
        items.append(URLQueryItem(name: "target", value: "apple"))
        if av1 {
            items.append(URLQueryItem(name: "formats", value: "av1"))
        }
        items.append(URLQueryItem(name: "include", value: motionInclude))
        components.queryItems = items
        return components.url
    }

    /// Each clip's motion: its timeline (walks carry `travel`) and a link to
    /// where its parts are, for pointing.
    static let motionInclude = "motion,motion.timeline"

    /// The one-time claim code a signed-in Masko MCP adds to a link
    /// (`&claim=mac_…`): sent once to link this install to that account.
    static func claimCode(in raw: String) -> String? {
        guard let items = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))?.queryItems,
              let code = items.first(where: { $0.name == "claim" })?.value,
              code.hasPrefix("mac_"), (40...80).contains(code.count) else { return nil }
        return code
    }

    /// Masko Agent's own download route for a canvas, which wants the install
    /// token: the public release, or with `key` the app link's latest. Pure.
    static func agentDeliveryURL(
        canvasId: String,
        key: String?,
        av1: Bool,
        baseURL: String = Constants.agentServiceBaseURL
    ) -> URL? {
        let encodedId = canvasId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? canvasId
        var components = URLComponents(string: "\(baseURL)/api/agent/mascots/\(encodedId)/delivery")
        var items: [URLQueryItem] = []
        if let key { items.append(URLQueryItem(name: "key", value: key)) }
        items.append(URLQueryItem(name: "target", value: "apple"))
        if av1 { items.append(URLQueryItem(name: "formats", value: "av1")) }
        items.append(URLQueryItem(name: "include", value: motionInclude))
        components?.queryItems = items
        return components?.url
    }

    /// The canvas id in an app link's path (`…/canvases/{id}/delivery`).
    static func canvasId(inAppLink appLink: URL) -> String? {
        let parts = appLink.path.split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(of: "canvases"), index + 1 < parts.count,
              isCanvasId(parts[index + 1]) else { return nil }
        return parts[index + 1]
    }

    /// The app key inside an app link.
    static func appKey(in appLink: URL) -> String? {
        URLComponents(url: appLink, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "key" })?.value
    }

    /// Canvas ids are UUIDs today; any short id-shaped value is accepted
    /// so the server, not this parser, says when one does not exist.
    static func isCanvasId(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 128
            && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    static func isAllowed(scheme: String, host: String) -> Bool {
        let isLoopback = host == "localhost" || host == "127.0.0.1" || host == "[::1]" || host == "::1"
        if isLoopback { return scheme == "http" || scheme == "https" }
        guard scheme == "https" else { return false }
        return host == "masko.ai" || host.hasSuffix(".masko.ai")
    }
}
