import Foundation

struct DesktopAuthorizationRedemption: Decodable {
    let authorization: DesktopAuthorizationMetadata
    let delivery: DesktopAuthorizationDelivery
}

/// Only mascot deliveries are applied. Any other kind, such as an app link
/// from an older web build, fails to decode and shows the could-not-apply
/// notice.
enum DesktopAuthorizationResourceKind: String, Decodable {
    case marketplaceMascot = "marketplace_mascot"
    case mascot
}

enum DesktopAuthorizationAction: String, Decodable {
    case install
    case update
}

struct DesktopAuthorizationMetadata: Decodable, Equatable {
    let id: String
    let resourceKind: DesktopAuthorizationResourceKind
    let resourceId: String
    let resourceVersion: String
    let action: DesktopAuthorizationAction
    let contentHash: String?
    let expiresAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case resourceKind = "resource_kind"
        case resourceId = "resource_id"
        case resourceVersion = "resource_version"
        case action
        case contentHash = "content_hash"
        case expiresAt = "expires_at"
    }
}

struct DesktopAuthorizationDelivery: Decodable {
    let kind: DesktopAuthorizationResourceKind
    let marketplaceConfig: MarketplaceConfigResponse?
    let mascotConfig: OwnerMascotConfigResponse?

    enum CodingKeys: String, CodingKey {
        case kind
        case config
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(DesktopAuthorizationResourceKind.self, forKey: .kind)
        switch kind {
        case .marketplaceMascot:
            marketplaceConfig = try container.decodeIfPresent(
                MarketplaceConfigResponse.self,
                forKey: .config
            )
            mascotConfig = nil
        case .mascot:
            mascotConfig = try container.decodeIfPresent(
                OwnerMascotConfigResponse.self,
                forKey: .config
            )
            marketplaceConfig = nil
        }
    }
}

/// An app package inventory row written by earlier builds. Kept only so old
/// receipt files still decode; nothing produces or sends it any more.
struct DesktopInstalledAppReport: Codable, Equatable, Sendable {
    let appId: String
    let appVersion: String
    let packageHash: String

    enum CodingKeys: String, CodingKey {
        case appId = "app_id"
        case appVersion = "app_version"
        case packageHash = "package_hash"
    }
}

struct DesktopInstalledMascotReport: Codable, Equatable, Sendable {
    let resourceKind: SavedMascotResourceKind
    let resourceId: String
    let resourceVersionNumber: Int
    let runtimeBuildId: String?
    let runtimeContentHash: String
    let isActive: Bool

    enum CodingKeys: String, CodingKey {
        case resourceKind = "resource_kind"
        case resourceId = "resource_id"
        case resourceVersionNumber = "resource_version_number"
        case runtimeBuildId = "runtime_build_id"
        case runtimeContentHash = "runtime_content_hash"
        case isActive = "is_active"
    }
}

struct DesktopMascotInventoryPayload: Encodable, Equatable, Sendable {
    let deviceId: String
    let mascots: [DesktopInstalledMascotReport]

    enum CodingKeys: String, CodingKey {
        case deviceId = "device_id"
        case mascots
    }
}

struct DesktopAuthorizationRedemptionPayload: Encodable, Equatable, Sendable {
    let code: String
    let deviceId: String

    enum CodingKeys: String, CodingKey {
        case code
        case deviceId = "device_id"
    }
}

enum DesktopAuthorizationClientError: Error, Equatable {
    case invalidResponse
    case server(status: Int, code: String?, message: String?)
}

/// A secure deep link: its one-time code, and whether it asks to put the
/// mascot on the desk once it is applied (`play=1`, the Studio's "Add to
/// Mac").
struct DesktopAuthorizationDeepLink: Equatable {
    let code: String
    let play: Bool

    init(code: String, play: Bool = false) {
        self.code = code
        self.play = play
    }

    /// Nil for any URL that is not a secure authorization link.
    init?(url: URL) {
        guard let scheme = url.scheme, Constants.acceptedURLSchemes.contains(scheme),
              let components = URLComponents(
                url: url,
                resolvingAgainstBaseURL: false
              ) else {
            return nil
        }
        let queryItems = components.queryItems ?? []

        let code: String?
        switch url.host {
        case "open":
            code = queryItems.first(where: { $0.name == "code" })?.value
        case "install" where url.pathComponents.dropFirst().first == "marketplace":
            // Current builds redeem through the canonical endpoint. Older
            // builds can still consume this code through the marketplace URL
            // adapter until they leave the supported-version window.
            code = queryItems.first(where: { $0.name == "token" })?.value
        default:
            code = nil
        }

        guard let code,
              code.hasPrefix("dsk_"),
              code.count <= 128 else {
            return nil
        }
        self.code = code
        // `1` or `true` mean yes; anything else, or no value, means no.
        let play = queryItems.first(where: { $0.name == "play" })?.value
        self.play = play == "1" || play == "true"
    }
}

struct DesktopAuthorizationClient {
    private struct APIError: Decodable {
        let code: String?
        let error: String?
    }

    private let baseURL: String
    private let session: URLSession

    init(
        baseURL: String = Constants.maskoBaseURL,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.session = session
    }

    func redeem(
        code: String,
        deviceId: String,
        apiKey: String
    ) async throws -> DesktopAuthorizationRedemption {
        guard let url = URL(string: "\(baseURL)/api/desktop/authorizations/redeem") else {
            throw DesktopAuthorizationClientError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        DesktopRequestAuthentication.apply(
            to: &request,
            credential: apiKey,
            deviceId: deviceId
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            DesktopAuthorizationRedemptionPayload(
                code: code,
                deviceId: deviceId
            )
        )

        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        do {
            return try JSONDecoder().decode(DesktopAuthorizationRedemption.self, from: data)
        } catch {
            throw DesktopAuthorizationClientError.invalidResponse
        }
    }

    func complete(
        authorizationId: String,
        deviceId: String,
        apiKey: String
    ) async throws {
        let encodedId = authorizationId.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed
        ) ?? authorizationId
        guard let url = URL(
            string: "\(baseURL)/api/desktop/authorizations/\(encodedId)/complete"
        ) else {
            throw DesktopAuthorizationClientError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        DesktopRequestAuthentication.apply(
            to: &request,
            credential: apiKey,
            deviceId: deviceId
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "device_id": deviceId,
        ])
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
    }

    func synchronizeInstalledMascots(
        _ mascots: [DesktopInstalledMascotReport],
        deviceId: String,
        apiKey: String
    ) async throws {
        guard let url = URL(string: "\(baseURL)/api/desktop/mascot-installations") else {
            throw DesktopAuthorizationClientError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        DesktopRequestAuthentication.apply(
            to: &request,
            credential: apiKey,
            deviceId: deviceId
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            DesktopMascotInventoryPayload(deviceId: deviceId, mascots: mascots)
        )
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            throw DesktopAuthorizationClientError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let body = try? JSONDecoder().decode(APIError.self, from: data)
            throw DesktopAuthorizationClientError.server(
                status: http.statusCode,
                code: body?.code,
                message: body?.error
            )
        }
    }
}
