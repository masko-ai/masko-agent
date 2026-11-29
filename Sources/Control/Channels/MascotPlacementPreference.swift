import Foundation

enum MascotPlacementPreference: String, Codable, Equatable, CaseIterable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case center
    case stayVisible
}
