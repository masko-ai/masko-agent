import Foundation

/// One public release of a canvas, as anyone can play it from its public
/// link. Public releases replace marketplace listings: no account and no
/// signed links (every file is a permanent public link). Masko Agent reads
/// them only through its own route with this install's token. A new release of the same
/// canvas gets a new `release_id`, which is what the update check compares.
struct PublicCanvasRelease {
    let canvasId: String
    let releaseId: String
    let number: Int
    /// For the player: asked with `formats=av1`, so each clip carries AV1
    /// alone when it has one, else HEVC.
    let delivery: MascotDeliveryResponse
    /// For the older engine, the prefetch and mask detection, which read
    /// `videos.hevc`: converted from the delivery asked without formats,
    /// where every clip carries HEVC.
    let config: MaskoAnimationConfig
    /// The canvas name the creator gave the release, else the graph name.
    let displayName: String
    /// The private app link this release was read from, key included, or
    /// nil for a public release. Its file links are signed and expire, and
    /// are renewed by fetching this same link again.
    var appLink: URL? = nil
}

enum PublicCanvasReleaseOutcome {
    case success(PublicCanvasRelease)
    /// The canvas has no public release (never released, or unpublished).
    case notFound
    case other(Int)
    case transport(Error)
}

enum PublicCanvasReleaseError: Error {
    case invalidResponse
    /// The two deliveries came from two releases (one was published between
    /// the two requests). The next check reads a consistent pair.
    case releaseChangedDuringFetch
}

/// Fetches releases through Masko Agent's route on masko.ai
/// (`/api/agent/mascots/{canvasId}/delivery`), always with this install's
/// token and never with an account.
///
/// Performance: two small GETs per fetch (player delivery and config
/// delivery, in parallel), only at install and in the 30-minute update poll;
/// a link refresh asks only for the player delivery.
enum PublicCanvasReleaseClient {
    static func url(canvasId: String, baseURL: String, av1: Bool) -> URL? {
        let encodedId = canvasId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? canvasId
        var components = URLComponents(string: "\(baseURL)/api/v1/public/canvases/\(encodedId)/delivery")
        // `apple` is the target the route knows; `macos` is answered with 400.
        var items = [URLQueryItem(name: "target", value: "apple")]
        if av1 {
            items.append(URLQueryItem(name: "formats", value: "av1"))
        }
        items.append(URLQueryItem(name: "include", value: MascotReleaseLink.motionInclude))
        components?.queryItems = items
        return components?.url
    }

    static func fetch(
        canvasId: String,
        baseURL: String = Constants.publicReleaseBaseURL,
        session: URLSession = .shared
    ) async -> PublicCanvasReleaseOutcome {
        async let player = get(agentURL(canvasId, key: nil, av1: true), session: session)
        async let config = get(agentURL(canvasId, key: nil, av1: false), session: session)
        switch (await player, await config) {
        case let (.success(playerData), .success(configData)):
            do {
                return .success(try decode(playerData: playerData, configData: configData, canvasId: canvasId))
            } catch {
                return .transport(error)
            }
        case (.notFound, _), (_, .notFound):
            return .notFound
        case let (.failure(outcome), _), let (_, .failure(outcome)):
            return outcome
        }
    }

    /// Reads the release a link names: the public route for a public link,
    /// the link itself for a private app link.
    static func fetch(
        link: MascotReleaseLink,
        baseURL: String = Constants.publicReleaseBaseURL,
        session: URLSession = .shared
    ) async -> PublicCanvasReleaseOutcome {
        switch link {
        case let .publicCanvas(canvasId):
            return await fetch(canvasId: canvasId, baseURL: baseURL, session: session)
        case let .appLink(canvasId, appLink):
            return await fetch(appLink: appLink, canvasId: canvasId, session: session)
        }
    }

    /// The installed mascot's current release, from the link it came from.
    static func fetch(for mascot: SavedMascot) async -> PublicCanvasReleaseOutcome {
        guard let canvasId = mascot.publicCanvasId else { return .notFound }
        if let link = mascot.appDeliveryLink.flatMap(URL.init(string:)) {
            return await fetch(appLink: link, canvasId: canvasId)
        }
        return await fetch(canvasId: canvasId)
    }

    /// A private app link: the same two answers as the public route, with
    /// signed file links. The key rides in the link, so no header is sent.
    static func fetch(
        appLink: URL,
        canvasId: String,
        session: URLSession = .shared
    ) async -> PublicCanvasReleaseOutcome {
        let key = MascotReleaseLink.appKey(in: appLink)
        async let player = get(agentURL(canvasId, key: key, av1: true), session: session)
        async let config = get(agentURL(canvasId, key: key, av1: false), session: session)
        switch (await player, await config) {
        case let (.success(playerData), .success(configData)):
            do {
                var release = try decode(playerData: playerData, configData: configData, canvasId: canvasId)
                release.appLink = appLink
                return .success(release)
            } catch {
                return .transport(error)
            }
        case (.notFound, _), (_, .notFound):
            return .notFound
        case let (.failure(outcome), _), let (_, .failure(outcome)):
            return outcome
        }
    }

    /// Only the player delivery of a private app link, for a link refresh:
    /// fetching the same link again renews its signed file links.
    static func fetchPlayerDelivery(
        appLink: URL,
        session: URLSession = .shared
    ) async -> PublicCanvasDeliveryOutcome {
        let agent = MascotReleaseLink.canvasId(inAppLink: appLink).flatMap {
            agentURL($0, key: MascotReleaseLink.appKey(in: appLink), av1: true)
        }
        return await playerDelivery(from: agent, session: session)
    }

    /// Only the player delivery, for a link refresh of the installed release.
    static func fetchPlayerDelivery(
        canvasId: String,
        baseURL: String = Constants.publicReleaseBaseURL,
        session: URLSession = .shared
    ) async -> PublicCanvasDeliveryOutcome {
        return await playerDelivery(from: agentURL(canvasId, key: nil, av1: true), session: session)
    }

    private static func playerDelivery(from agent: URL?, session: URLSession) async -> PublicCanvasDeliveryOutcome {
        switch await get(agent, session: session) {
        case .success(let data):
            guard let delivery = try? Envelope.decode(data).delivery.deliveryJSON else {
                return .failure(.transport(PublicCanvasReleaseError.invalidResponse))
            }
            return .success(delivery)
        case .notFound:
            return .notFound
        case .failure(let outcome):
            return .failure(outcome)
        }
    }

    enum PublicCanvasDeliveryOutcome {
        case success(Data)
        case notFound
        case failure(PublicCanvasReleaseOutcome)
    }

    /// Reads the two answers of the public route into one release. Pure.
    static func decode(playerData: Data, configData: Data, canvasId: String) throws -> PublicCanvasRelease {
        let player = try Envelope.decode(playerData)
        let configEnvelope = try Envelope.decode(configData)
        guard player.releaseId == configEnvelope.releaseId else {
            throw PublicCanvasReleaseError.releaseChangedDuringFetch
        }
        // The config answer carries HEVC links, which the saved config keeps.
        let graph = configEnvelope.delivery.runtimeGraph
        let config = graph.toAnimationConfig()
        let canvasName = graph.canvasName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return PublicCanvasRelease(
            canvasId: canvasId,
            releaseId: player.releaseId,
            number: player.number,
            delivery: player.delivery,
            config: config,
            displayName: canvasName.flatMap { $0.isEmpty ? nil : $0 } ?? config.name
        )
    }

    /// `{"data": {"release_id", "number", "delivery"}}`.
    private struct Envelope: Decodable {
        struct Body: Decodable {
            let releaseId: String
            let number: Int
            let delivery: MascotDeliveryResponse

            enum CodingKeys: String, CodingKey {
                case releaseId = "release_id"
                case number
                case delivery
            }
        }
        let data: Body

        static func decode(_ data: Data) throws -> Body {
            try JSONDecoder().decode(Envelope.self, from: data).data
        }
    }

    private enum Response {
        case success(Data)
        case notFound
        case failure(PublicCanvasReleaseOutcome)
    }

    /// Masko Agent's download route for a canvas, on masko.ai.
    private static func agentURL(_ canvasId: String, key: String?, av1: Bool) -> URL? {
        MascotReleaseLink.agentDeliveryURL(canvasId: canvasId, key: key, av1: av1)
    }

    /// Download through Masko Agent's route with the install token: the only
    /// way this app gets a mascot, so every play is counted for this install.
    /// masko.ai not knowing the token gets one fresh token and one retry.
    private static func get(_ agent: URL?, session: URLSession) async -> Response {
        guard let agent else { return .failure(.other(-1)) }
        for attempt in 0..<2 {
            guard let token = await AgentInstallToken.current(session: session) else {
                print("[masko-agent] no install token, so no mascot download")
                return .failure(.other(401))
            }
            var request = URLRequest(url: agent)
            request.setValue(token, forHTTPHeaderField: AgentInstallToken.header)
            let data: Data, response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                return .failure(.transport(error))
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            // Only a refused install token earns a new one; a refused app key
            // in the link is the link's problem.
            let tokenRefused = (response as? HTTPURLResponse)?
                .value(forHTTPHeaderField: AgentInstallToken.requiredHeader) != nil
            if status == 401, tokenRefused, attempt == 0 {
                AgentInstallToken.forget(token)
                continue
            }
            // A 404 that is not Masko's JSON answer: the route is missing on
            // this server, not the mascot.
            if status == 404, !isMaskoJSON(data) {
                return .failure(.other(404))
            }
            return classify(data: data, status: status, url: agent)
        }
        return .failure(.other(401))
    }

    private static func isMaskoJSON(_ data: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
    }

    private static func classify(data: Data, status: Int, url: URL) -> Response {
        switch status {
        case 200: return .success(data)
        case 404: return .notFound
        default:
            print("[masko-agent] mascot download failed: HTTP \(status) for \(url.path)")
            return .failure(.other(status))
        }
    }

}
