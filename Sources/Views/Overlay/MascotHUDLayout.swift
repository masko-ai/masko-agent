import AppKit
import Foundation
import QuartzCore

/// What the HUD layout reads from and writes to the overlay. OverlayManager
/// is the one production host; the protocol stays so tests can fake it.
@MainActor
protocol MascotHUDLayoutHost: AnyObject {
    var mascotFrameForHUD: NSRect? { get }
    var statsFrameForPermissionHUD: NSRect? { get }
    var hasMascotPermissionPanelForHUD: Bool { get }
    var isExpandedPresentationActiveForPermissionHUD: Bool { get }
    var permissionScreenFrameForHUD: NSRect { get }

    func setMascotFrameForHUD(_ frame: NSRect, animated: Bool)
    func setPermissionPanelFrameForHUD(_ frame: NSRect)
    func syncMascotRuntimeAfterResize(side: CGFloat, origin: CGPoint)
    func syncMascotDebugInsetsAfterResize()
}

/// Resizes the mascot panel and places the permission panel next to it.
/// Repositioning is coalesced to the next run loop tick to break recursive
/// layout cycles (setFrame, SwiftUI layout, onContentSizeChange, setFrame).
@MainActor
final class MascotHUDLayout {
    typealias AsyncScheduler = @MainActor (@escaping @MainActor () -> Void) -> Void
    typealias LiveResizeTransaction = @MainActor (@escaping @MainActor () -> Void) -> Void

    private weak var host: MascotHUDLayoutHost?
    private let preferences: MascotOverlayPreferences
    private let asyncScheduler: AsyncScheduler
    private let liveResizeTransaction: LiveResizeTransaction
    private var repositionScheduled = false
    private(set) var config: PermissionHUDConfig

    init(
        host: MascotHUDLayoutHost,
        preferences: MascotOverlayPreferences = MascotOverlayPreferences(),
        asyncScheduler: @escaping AsyncScheduler = MascotHUDLayout.defaultAsyncScheduler,
        liveResizeTransaction: @escaping LiveResizeTransaction = MascotHUDLayout.defaultLiveResizeTransaction
    ) {
        self.host = host
        self.preferences = preferences
        self.asyncScheduler = asyncScheduler
        self.liveResizeTransaction = liveResizeTransaction
        self.config = Self.makeConfig(preferences: preferences)
    }

    // MARK: - Mascot size

    func resizeMascot(to pixels: Int, animated: Bool) {
        guard let frame = host?.mascotFrameForHUD else { return }
        let side = CGFloat(pixels)
        let newFrame = NSRect(
            x: frame.origin.x,
            y: frame.origin.y - (side - frame.height),
            width: side,
            height: side
        )
        host?.setMascotFrameForHUD(newFrame, animated: animated)
        host?.syncMascotRuntimeAfterResize(side: side, origin: newFrame.origin)
        host?.syncMascotDebugInsetsAfterResize()
        scheduleReposition()
    }

    /// One step of a handle drag, with implicit layer animations off so the
    /// mascot follows the pointer without lag.
    func resizeMascotLive(to pixels: Int) {
        liveResizeTransaction { [weak self] in
            self?.resizeMascot(to: pixels, animated: false)
        }
    }

    // MARK: - Permission panel

    func resetConfig() -> PermissionHUDConfig {
        let nextConfig = Self.makeConfig(preferences: preferences)
        nextConfig.onContentSizeChange = { [weak self] _ in
            self?.scheduleReposition()
        }
        config = nextConfig
        return nextConfig
    }

    /// The stats pill is drawn inside the overlay host panel, which moves
    /// with the mascot, so only the permission panel needs placing.
    func syncPermissionPanel() {
        #if DEBUG
        PerfMonitor.shared.track(.syncPermissionPanel)
        #endif

        guard let host,
              host.hasMascotPermissionPanelForHUD,
              !host.isExpandedPresentationActiveForPermissionHUD,
              let mascotFrame = host.mascotFrameForHUD,
              let layout = MascotHUDLayoutPolicy.permissionLayout(
                  mascotFrame: mascotFrame,
                  statsFrame: host.statsFrameForPermissionHUD,
                  contentSize: config.contentSize,
                  screenFrame: host.permissionScreenFrameForHUD
              )
        else { return }

        host.setPermissionPanelFrameForHUD(layout.rect)
        config.tailSide = layout.tailSide
        config.tailPercent = layout.tailPercent
    }

    func scheduleReposition() {
        guard !repositionScheduled else { return }
        repositionScheduled = true
        asyncScheduler { [weak self] in
            guard let self else { return }
            self.repositionScheduled = false
            self.syncPermissionPanel()
        }
    }

    private static func makeConfig(preferences: MascotOverlayPreferences) -> PermissionHUDConfig {
        PermissionHUDConfig(scaleGetter: { preferences.dialogScale })
    }

    private static func defaultAsyncScheduler(_ action: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async {
            Task { @MainActor in
                action()
            }
        }
    }

    private static func defaultLiveResizeTransaction(_ action: @escaping @MainActor () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        action()
        CATransaction.commit()
    }
}
