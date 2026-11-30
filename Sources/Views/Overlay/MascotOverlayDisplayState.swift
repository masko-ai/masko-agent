import AppKit
import Foundation

@MainActor
@Observable
final class MascotOverlayDisplayState {
    nonisolated static let statsSurfaceDefinition = MaskoSurfaceDefinition(
        id: "host.stats",
        archetype: .hud
    )
    private nonisolated static let statsPriority: Double = 70
    typealias VisibleScreenFramesProvider = () -> [NSRect]

    private let visibleScreenFrames: VisibleScreenFramesProvider
    private let facingPolicy = MascotFacingPolicy()
    private(set) var isStatsAutoHidden: Bool = false
    private(set) var statsAutoHideOpacity: CGFloat = 1
    /// The real SwiftUI size of the host-rendered stats stack. Window
    /// placement and surface participation read this same value, so a toast
    /// can never be positioned from a synthetic 28pt pill while the rendered
    /// stack is taller.
    private(set) var statsContentSize = MascotOverlayGeometry.defaultStatsFittingSize
    private(set) var isFacingMirrored: Bool = false
    private var presentation: MascotPresentationConfig?
    var onSurfaceParticipationChanged: (() -> Void)?
    var onStatsGeometryChanged: (() -> Void)?

    /// Stats is host-rendered, but its spatial policy is declared here by the
    /// surface owner rather than synthesized by OverlayManager.
    var statsSurfaceParticipation: MaskoSurfaceParticipation {
        MaskoSurfaceParticipation(
            definition: Self.statsSurfaceDefinition,
            attention: MaskoSurfaceAttention(
                mode: .background,
                priority: Self.statsPriority
            )
        )
    }

    init(
        visibleScreenFrames: @escaping VisibleScreenFramesProvider = {
            NSScreen.screens.map(\.visibleFrame)
        }
    ) {
        self.visibleScreenFrames = visibleScreenFrames
    }

    func fadeOutStatsForAutoHide() {
        statsAutoHideOpacity = 0
    }

    func orderOutStatsForAutoHide() {
        guard !isStatsAutoHidden else { return }
        isStatsAutoHidden = true
        onSurfaceParticipationChanged?()
    }

    func prepareStatsForAutoHideRestore() {
        let changed = isStatsAutoHidden
        isStatsAutoHidden = false
        statsAutoHideOpacity = 0
        if changed { onSurfaceParticipationChanged?() }
    }

    func fadeInStatsFromAutoHide() {
        let changed = isStatsAutoHidden
        isStatsAutoHidden = false
        statsAutoHideOpacity = 1
        if changed { onSurfaceParticipationChanged?() }
    }

    func resetStatsAutoHide() {
        let changed = isStatsAutoHidden
        isStatsAutoHidden = false
        statsAutoHideOpacity = 1
        if changed { onSurfaceParticipationChanged?() }
    }

    func setStatsContentSize(_ size: CGSize) {
        let normalized = CGSize(
            width: MascotOverlayGeometry.statsWidth,
            height: max(size.height, MascotOverlayGeometry.statsDefaultHeight)
        )
        guard abs(normalized.width - statsContentSize.width) > 0.5
           || abs(normalized.height - statsContentSize.height) > 0.5 else {
            return
        }
        statsContentSize = normalized
        onStatsGeometryChanged?()
    }

    func setPresentation(_ presentation: MascotPresentationConfig?) {
        self.presentation = presentation
    }

    func updateMascotFacing(origin: CGPoint, side: CGFloat) {
        let naturalFacing = presentation?.naturalFacing ?? .neutral
        let frame = NSRect(origin: origin, size: CGSize(width: side, height: side))
        setFacingMirrored(
            facingPolicy.mirroredState(
                naturalFacing: naturalFacing,
                mascotFrame: frame,
                visibleScreenFrames: visibleScreenFrames(),
                fallbackScreenFrame: NSScreen.main?.visibleFrame,
                previousMirrored: isFacingMirrored
            )
        )
    }

    private func setFacingMirrored(_ mirrored: Bool) {
        guard isFacingMirrored != mirrored else { return }
        isFacingMirrored = mirrored
    }
}
