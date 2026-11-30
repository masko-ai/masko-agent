import AppKit
import Foundation

@MainActor
protocol MascotPermissionPanelLifecycleHost: AnyObject {
    var permissionPanelForLifecycle: NSPanel? { get }
    var activeRequestIDsForLifecycle: Set<UUID> { get }

    func focusPermissionPanelForLifecycle(_ panel: NSPanel)
    func schedulePermissionPanelLifecycleReposition()
    func dismissResolvedExpandedRequestForLifecycle(activeRequestIds: Set<UUID>)
}

@MainActor
final class MascotPermissionPanelLifecycleCoordinator {
    typealias Scheduler = (@escaping @MainActor () -> Void) -> Void

    private weak var host: MascotPermissionPanelLifecycleHost?
    private let inputCoordinator: MascotPermissionInputCoordinator
    private let scheduleActiveRequestChange: Scheduler

    init(
        host: MascotPermissionPanelLifecycleHost,
        inputCoordinator: MascotPermissionInputCoordinator,
        scheduleActiveRequestChange: @escaping Scheduler = { action in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                Task { @MainActor in action() }
            }
        }
    ) {
        self.host = host
        self.inputCoordinator = inputCoordinator
        self.scheduleActiveRequestChange = scheduleActiveRequestChange
    }

    func replaceHandlers() {
        inputCoordinator.replaceHandlers(
            onActiveRequestsChanged: { [weak self] in
                self?.handleActiveRequestsChanged()
            },
            onRequestTextInputFocus: { [weak self] in
                self?.focusTextInput()
            }
        )
    }

    private func handleActiveRequestsChanged() {
        scheduleActiveRequestChange { [weak self] in
            guard let self, let host = self.host else { return }
            host.schedulePermissionPanelLifecycleReposition()
            host.dismissResolvedExpandedRequestForLifecycle(
                activeRequestIds: host.activeRequestIDsForLifecycle
            )
        }
    }

    private func focusTextInput() {
        guard let panel = host?.permissionPanelForLifecycle else { return }
        host?.focusPermissionPanelForLifecycle(panel)
    }
}
