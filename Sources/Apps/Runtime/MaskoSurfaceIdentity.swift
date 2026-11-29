import Foundation

enum MaskoSurfaceIdentity: Hashable, Sendable {
    case slot(appId: String, surfaceId: String)
    case instance(appId: String, surfaceId: String, instanceId: String)

    var appId: String {
        switch self {
        case .slot(let appId, _), .instance(let appId, _, _):
            return appId
        }
    }

    var surfaceId: String {
        switch self {
        case .slot(_, let surfaceId), .instance(_, let surfaceId, _):
            return surfaceId
        }
    }

    var instanceId: String? {
        switch self {
        case .slot:
            return nil
        case .instance(_, _, let instanceId):
            return instanceId
        }
    }

    init(appId: String, surfaceId: String, instanceId: String?) {
        if let instanceId {
            self = .instance(appId: appId, surfaceId: surfaceId, instanceId: instanceId)
        } else {
            self = .slot(appId: appId, surfaceId: surfaceId)
        }
    }
}
