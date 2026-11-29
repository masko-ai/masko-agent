import AppKit
import Foundation

@MainActor
final class MascotOverlayMovementCoordinator: MascotOverlayPlacementSurface {
    typealias PanelProvider = () -> OverlayPanel?
    typealias RuntimeProvider = () -> MascotPlayerRuntime?
    typealias CurrentSizeProvider = () -> Int
    typealias Effect = () -> Void

    private let panel: PanelProvider
    private let runtime: RuntimeProvider
    private let currentSizePixels: CurrentSizeProvider
    private let savePosition: Effect
    private let scheduleHUDReposition: Effect
    private let notifyPlacementChanged: Effect

    private var physicsEngine: PhysicsEngine?

    init(
        panel: @escaping PanelProvider,
        runtime: @escaping RuntimeProvider,
        currentSizePixels: @escaping CurrentSizeProvider,
        savePosition: @escaping Effect,
        scheduleHUDReposition: @escaping Effect,
        notifyPlacementChanged: @escaping Effect = {}
    ) {
        self.panel = panel
        self.runtime = runtime
        self.currentSizePixels = currentSizePixels
        self.savePosition = savePosition
        self.scheduleHUDReposition = scheduleHUDReposition
        self.notifyPlacementChanged = notifyPlacementChanged
    }

    func attachPhysicsEngine(_ engine: PhysicsEngine) {
        engine.screenResolver = { [weak self] in self?.panel()?.screen }
        physicsEngine = engine
        engine.updateScreenBounds()
    }

    /// Re-snapshot the physics bounds from the panel's current screen.
    /// Called when the panel changes screens or display geometry changes.
    func refreshScreenBounds() {
        physicsEngine?.updateScreenBounds()
    }

    func stopPhysics() {
        physicsEngine?.stop()
        physicsEngine = nil
    }

    func placeMascot(_ preference: MascotPlacementPreference, animated: Bool) {
        guard let panel = panel(), let physicsEngine,
              let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let origin = MascotPlacementPolicy.origin(
            for: preference,
            panelSize: panel.frame.size,
            screenFrame: screen.visibleFrame
        )
        physicsEngine.place(at: origin, animated: animated)
        savePosition()
        scheduleHUDReposition()
        notifyPlacementChanged()
    }

    /// Moves the mascot window's origin to `origin`, kept on its screen, in
    /// `duration` seconds. Returns where it goes, or nil without a mascot.
    @discardableResult
    func glide(toOrigin origin: CGPoint, duration: TimeInterval) -> CGPoint? {
        guard let panel = panel(), let physicsEngine else { return nil }
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: origin.x + panel.frame.width / 2, y: origin.y + panel.frame.height / 2)) }
            ?? panel.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? panel.frame
        let side = panel.frame.width
        let clamped = CGPoint(
            x: min(max(origin.x, visible.minX - side * 0.25), visible.maxX - side * 0.75),
            y: min(max(origin.y, visible.minY), visible.maxY - side * 0.75)
        )
        physicsEngine.place(at: clamped, animated: duration > 0, duration: duration)
        savePosition()
        scheduleHUDReposition()
        notifyPlacementChanged()
        return clamped
    }

    func applyPhysicsPosition(_ position: CGPoint) {
        guard let panel = panel() else { return }
        let pixelAlignedPosition = CGPoint(x: position.x.rounded(), y: position.y.rounded())
        guard panel.frame.origin != pixelAlignedPosition else { return }
        #if DEBUG
        PerfMonitor.shared.measure(.setFrameOrigin, threshold: 8) {
            panel.setFrameOrigin(pixelAlignedPosition)
        }
        #else
        panel.setFrameOrigin(pixelAlignedPosition)
        #endif
        scheduleHUDReposition()
    }

    func syncAfterResize(side: CGFloat, origin: CGPoint) {
        physicsEngine?.updatePanelSize(side)
        physicsEngine?.setPosition(origin)
    }

    func syncDebugInsetsAfterResize() {
        guard let insets = physicsEngine?.maskInsets else { return }
        runtime()?.debugMaskInsets = (insets.top, insets.bottom, insets.left, insets.right)
    }

    func beginDrag() {
        physicsEngine?.beginDrag()
    }

    func endDrag(at origin: CGPoint, releaseIntent: DragReleaseIntent = .place) {
        physicsEngine?.endDrag(at: origin, releaseIntent: releaseIntent)
    }

    func repairPanelIfNeeded(_ mascotPanel: OverlayPanel) {
        let frame = mascotPanel.frame
        let screen = mascotPanel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let hasValidSize = frame.width >= MascotOverlayStartupPolicy.minMascotSide
            && frame.height >= MascotOverlayStartupPolicy.minMascotSide
        let intersectsScreen = screen.intersects(frame)
        guard !(hasValidSize && intersectsScreen) else { return }

        let repaired = MascotOverlayStartupPolicy.clampedRect(
            origin: frame.origin,
            side: CGFloat(currentSizePixels()),
            screenFrame: screen
        )
        mascotPanel.setFrame(repaired, display: true, animate: false)
        syncAfterResize(side: repaired.width, origin: repaired.origin)
        savePosition()
        scheduleHUDReposition()
        notifyPlacementChanged()
        print("[masko-agent] Repaired mascot frame from \(frame) to \(repaired)")
    }
}
