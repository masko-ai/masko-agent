import Foundation

@MainActor
final class AppStoreInstallRouteCoordinator {
    private let localServer: LocalServer
    private let installDevMascot: @MainActor (DevMascotInstallRequest) -> UUID?
    private let removeDevMascots: @MainActor (DevMascotRemoveRequest) -> Int
    /// Puts an installed dev mascot on the desk.
    private let useMascot: @MainActor (UUID) -> Void

    init(
        localServer: LocalServer,
        installDevMascot: @escaping @MainActor (DevMascotInstallRequest) -> UUID? = { _ in nil },
        removeDevMascots: @escaping @MainActor (DevMascotRemoveRequest) -> Int = { _ in 0 },
        useMascot: @escaping @MainActor (UUID) -> Void
    ) {
        self.localServer = localServer
        self.installDevMascot = installDevMascot
        self.removeDevMascots = removeDevMascots
        self.useMascot = useMascot
    }

    func install() {
        localServer.onDevMascotInstallReceived = { [weak self] request in
            Task { @MainActor in
                self?.handleDevInstall(request)
            }
        }
        localServer.onDevMascotRemoveReceived = { [weak self] request in
            Task { @MainActor in
                self?.handleDevRemove(request)
            }
        }
    }

    func stop() {
        localServer.onDevMascotInstallReceived = nil
        localServer.onDevMascotRemoveReceived = nil
    }

    private func handleDevInstall(_ request: DevMascotInstallRequest) {
        if let mascotId = installDevMascot(request),
           request.activate ?? true {
            useMascot(mascotId)
        }
    }

    private func handleDevRemove(_ request: DevMascotRemoveRequest) {
        let removed = removeDevMascots(request)
        print("[masko-agent] Dev mascot remove: \(removed) removed")
    }
}
