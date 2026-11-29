import Foundation

struct DevMascotInstallRequest: Codable {
    let slug: String?
    let activate: Bool?
    let config: MaskoAnimationConfig
}

struct DevMascotRemoveRequest: Codable {
    let slug: String?
    let name: String?
}
