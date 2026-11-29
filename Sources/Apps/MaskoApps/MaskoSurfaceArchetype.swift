import Foundation

/// What kind of surface a participant is. The arbiter reads its layer to
/// order surfaces back to front.
enum MaskoSurfaceArchetype: String, Codable, Hashable, Sendable, CaseIterable {
    case panel
    case notice
    case space
    case hud

    var layer: MaskoSurfaceLayer {
        switch self {
        case .panel: return .panel
        case .notice: return .notice
        case .space: return .space
        case .hud: return .hud
        }
    }
}

enum MaskoSurfaceLayer: String, Hashable, Sendable {
    case panel
    case notice
    case space
    case hud

    var rank: Int {
        switch self {
        case .panel: return 1
        case .notice: return 2
        case .hud: return 3
        case .space: return 4
        }
    }
}

enum MaskoSurfaceCardinality: Hashable, Sendable {
    case one
    case stack(limit: Int)
    case oneQueued

    var limit: Int {
        switch self {
        case .one, .oneQueued: return 1
        case .stack(let limit): return limit
        }
    }
}
