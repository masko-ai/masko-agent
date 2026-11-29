import Foundation

enum DesktopClientMetadata {
    static let authorizationCapability = "desktop_authorization_v1"
    static let mascotDeliveryCapability = "mascot_delivery_v1"
    /// Lets `GET /api/desktop/mascots` answer. On the web it gates only that
    /// list and the library routes, so declaring it changes nothing else.
    static let ownedMascotsCapability = "owned_mascots_v1"

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? "unknown"
    }

    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
    }

    static let capabilities = [
        authorizationCapability,
        mascotDeliveryCapability,
        ownedMascotsCapability,
    ]
}

/// Applies the common credential, device identity, and client capability
/// headers for every authenticated Core request.
enum DesktopRequestAuthentication {
    static func apply(
        to request: inout URLRequest,
        credential: String,
        deviceId: String
    ) {
        request.setValue(
            "Bearer \(credential)",
            forHTTPHeaderField: "Authorization"
        )
        request.setValue(
            deviceId,
            forHTTPHeaderField: DesktopDeviceIdentity.requestHeader
        )
        request.setValue(
            DesktopClientMetadata.version,
            forHTTPHeaderField: "X-Masko-Desktop-Version"
        )
        request.setValue(
            DesktopClientMetadata.build,
            forHTTPHeaderField: "X-Masko-Desktop-Build"
        )
        request.setValue(
            DesktopClientMetadata.capabilities.joined(separator: ","),
            forHTTPHeaderField: "X-Masko-Desktop-Capabilities"
        )
        request.setValue(
            AnalyticsService.shared.isEnabled ? "true" : "false",
            forHTTPHeaderField: "X-Masko-Analytics-Enabled"
        )
    }
}
