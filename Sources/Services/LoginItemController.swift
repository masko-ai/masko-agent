import Foundation
import ServiceManagement

/// The menu bar's Open at login: Masko itself as a macOS login item
/// (`SMAppService.mainApp`). macOS keeps the state, so it is read live and
/// never stored by Masko.
///
/// Performance: one Service Management call per read or change, only when
/// the menu opens or the person toggles it.
@Observable
@MainActor
final class LoginItemController {
    static let shared = LoginItemController()

    /// Whether Masko opens at login. Refreshed from macOS each time the
    /// menu reads it, so a change made in System Settings shows.
    private(set) var isEnabled: Bool

    private let service: any LoginItemService

    init(service: any LoginItemService = MainAppLoginItemService()) {
        self.service = service
        self.isEnabled = service.status == .enabled
    }

    func refresh() {
        isEnabled = service.status == .enabled
    }

    /// Turns it on or off. When macOS needs the person's approval, Login
    /// Items in System Settings opens.
    func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            print("[masko-agent] open at login change failed: \(error.localizedDescription)")
        }
        if enabled, service.status == .requiresApproval {
            service.openLoginItemsSettings()
        }
        refresh()
        AnalyticsService.shared.track(.loginItemChanged, properties: [
            "enabled": isEnabled,
            "requested": enabled,
        ])
    }
}

/// What Masko asks macOS about its login item. A protocol so tests use a
/// fake instead of changing the real login items.
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openLoginItemsSettings()
}

struct MainAppLoginItemService: LoginItemService {
    var status: SMAppService.Status { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}
