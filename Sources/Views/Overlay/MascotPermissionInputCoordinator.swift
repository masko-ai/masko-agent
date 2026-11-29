import Foundation

@MainActor
protocol MascotPermissionInputSurface: AnyObject {
    @discardableResult
    func onActiveRequestsChanged(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token

    @discardableResult
    func onRequestTextInputFocus(_ handler: @escaping () -> Void) -> ControlInteractionLifecycleEvents.Token

    func removeLifecycleHandler(_ token: ControlInteractionLifecycleEvents.Token)
}

extension ControlInteractionSurface: MascotPermissionInputSurface {}

@MainActor
final class MascotPermissionInputCoordinator {
    private let surface: any MascotPermissionInputSurface
    private var activeRequestsToken: ControlInteractionLifecycleEvents.Token?
    private var textInputFocusToken: ControlInteractionLifecycleEvents.Token?

    init(surface: any MascotPermissionInputSurface) {
        self.surface = surface
    }

    func replaceHandlers(
        onActiveRequestsChanged: @escaping () -> Void,
        onRequestTextInputFocus: @escaping () -> Void
    ) {
        removeHandlers()
        activeRequestsToken = surface.onActiveRequestsChanged(onActiveRequestsChanged)
        textInputFocusToken = surface.onRequestTextInputFocus(onRequestTextInputFocus)
    }

    func removeHandlers() {
        if let token = activeRequestsToken {
            surface.removeLifecycleHandler(token)
            activeRequestsToken = nil
        }
        if let token = textInputFocusToken {
            surface.removeLifecycleHandler(token)
            textInputFocusToken = nil
        }
    }
}
