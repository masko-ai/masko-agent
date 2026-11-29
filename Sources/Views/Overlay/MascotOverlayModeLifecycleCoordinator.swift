import AppKit
import Foundation

@MainActor
protocol MascotOverlayModeLifecycleHost: AnyObject {
    var isAnySessionWorkingForModeRestore: Bool { get }

    func setMascotOverlayEnabledForModeLifecycle(_ enabled: Bool)
    func cancelSnoozeForModeLifecycle()
    func persistCurrentMascotOriginForModeSwitch()
    func teardownMascotForModeSwitch(clearConfig: Bool)
    func showConfigOverlayForModeLifecycle(_ config: MaskoAnimationConfig)
    func updateAutoHideAfterModeRestore(isWorking: Bool)
    func restoreSnoozedOverlayForModeLifecycle(config: MaskoAnimationConfig?) -> Bool
}

@MainActor
final class MascotOverlayModeLifecycleCoordinator {
    private weak var host: (any MascotOverlayModeLifecycleHost)?
    private let preferences: MascotOverlayPreferences
    private let now: () -> Date

    init(
        host: any MascotOverlayModeLifecycleHost,
        preferences: MascotOverlayPreferences = MascotOverlayPreferences(),
        now: @escaping () -> Date = Date.init
    ) {
        self.host = host
        self.preferences = preferences
        self.now = now
    }

    func enableOverlay() {
        preferences.isOverlayEnabled = true
        host?.setMascotOverlayEnabledForModeLifecycle(true)
    }

    func disableOverlay() {
        guard let host else { return }
        preferences.isOverlayEnabled = false
        host.setMascotOverlayEnabledForModeLifecycle(false)
        host.cancelSnoozeForModeLifecycle()
        host.persistCurrentMascotOriginForModeSwitch()
        host.teardownMascotForModeSwitch(clearConfig: false)
    }

    func restoreIfNeeded() {
        guard let host else { return }

        if !preferences.isOverlayEnabled {
            return
        }

        if host.restoreSnoozedOverlayForModeLifecycle(config: persistedConfig()) {
            return
        }

        guard let config = persistedConfig() else { return }
        host.showConfigOverlayForModeLifecycle(config)
        host.updateAutoHideAfterModeRestore(isWorking: host.isAnySessionWorkingForModeRestore)
    }

    private func persistedConfig() -> MaskoAnimationConfig? {
        guard let data = preferences.overlayConfigData,
              let config = try? JSONDecoder().decode(MaskoAnimationConfig.self, from: data) else {
            return nil
        }
        return MascotConfigUpgrader.upgrade(config)
    }
}
