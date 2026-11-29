import Foundation

/// Main-actor boundary for overlay presentation actions owned by the app shell.
///
/// Control and stores can request presentation changes without knowing the
/// concrete overlay manager or panel implementation.
@MainActor
protocol OverlayPresentationSurface: AnyObject {
    var isExpandedInteractionActive: Bool { get }
    func showExpandedPermission()
    func showExpandedAsk(id: UUID)
    func showSessionSwitcher()
    func updateSessionSwitcher()
    func dismissSessionSwitcher()
    func repositionForToast()
}
