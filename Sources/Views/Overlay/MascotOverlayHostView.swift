import QuartzCore
import SwiftUI

/// Shared geometry for the mascot-anchored overlay host. The ring wraps the
/// mascot with a fixed margin and SCALES with the mascot's current side, so a
/// big mascot gets a big ring and a small one a small ring - the ring is never a
/// fixed size that floats off a large mascot. The host panel (sized by
/// `MascotPanelBuilder`) and every mascot-centered renderer derive their
/// outer dimensions from here, so they stay in lockstep at any size.
enum MascotOverlayGeometry {
    /// Gap between the mascot square edge and the ring, on each side.
    static let ringGap: CGFloat = 40
    /// Room above and below the ring for a label (count / cue), each side.
    static let labelHeadroom: CGFloat = 64
    static let statsWidth = MascotOverlayPanelLayoutPolicy.statsWidth
    static let statsDefaultHeight: CGFloat = 28
    static let statsVerticalGap = MascotOverlayPanelLayoutPolicy.panelSpacing
    static let defaultStatsFittingSize = CGSize(width: statsWidth, height: statsDefaultHeight)

    /// Ring outer diameter that wraps a mascot of the given side.
    static func ringDiameter(mascotSide: CGFloat) -> CGFloat {
        mascotSide + ringGap * 2
    }

    /// Square side of the host panel that holds the ring plus its labels.
    static func hostSide(mascotSide: CGFloat) -> CGFloat {
        ringDiameter(mascotSide: mascotSide) + labelHeadroom * 2
    }

    /// Quick actions dial: chip diameter, and the distance between two chips
    /// along the ring.
    static let dialChipSize: CGFloat = 46
    static let dialChipSpacing: CGFloat = 60

    /// Where chip `index` of `count` sits in a host of `hostSide`, in view
    /// coordinates: a tight arc on the ring, centred at 12 o'clock, a fixed
    /// pixel gap apart. Pure.
    static func dialChipCenter(index: Int, count: Int, hostSide: CGFloat) -> CGPoint {
        let center = hostSide / 2
        let radius = ringDiameter(mascotSide: mascotSide(hostSize: CGSize(width: hostSide, height: hostSide))) / 2
        let step = Double(dialChipSpacing / radius)
        let centerIndex = Double(max(count, 1) - 1) / 2.0
        let angle = -Double.pi / 2 + (Double(index) - centerIndex) * step
        return CGPoint(x: center + CGFloat(cos(angle)) * radius, y: center + CGFloat(sin(angle)) * radius)
    }

    /// While the dial is open, the host takes clicks everywhere except a
    /// round hole over the mascot that stays inside the ring of chips. A
    /// square hole cut the inner corner off chips on the diagonals, so those
    /// clicks fell through to the mascot and closed the dial. Pure.
    static func dialTakesClick(at point: CGPoint, hostSize: CGSize) -> Bool {
        let radius = ringDiameter(mascotSide: mascotSide(hostSize: hostSize)) / 2
        // A selected chip grows to 1.18x; keep a little margin past that.
        let hole = max(0, radius - dialChipSize * 0.62)
        let dx = point.x - hostSize.width / 2
        let dy = point.y - hostSize.height / 2
        return (dx * dx + dy * dy).squareRoot() >= hole
    }

    static func mascotSide(hostSize: CGSize) -> CGFloat {
        max(0, min(hostSize.width, hostSize.height) - ringGap * 2 - labelHeadroom * 2)
    }

    /// Exact screen-space canvas used by the shared space host. Surface layout,
    /// the native child panel, and diagnostics must all derive from this one
    /// frame so a declared size ceiling cannot describe pixels the host does
    /// not physically provide.
    static func hostFrame(mascotFrame: CGRect) -> CGRect {
        let side = hostSide(mascotSide: mascotFrame.width)
        return CGRect(
            x: mascotFrame.midX - side / 2,
            y: mascotFrame.midY - side / 2,
            width: side,
            height: side
        )
    }

    /// Ring line thickness, scaled to the ring then clamped so it is never
    /// hairline-thin on a huge mascot nor chunky on a tiny one.
    static func ringThickness(mascotSide: CGFloat) -> CGFloat {
        min(max(ringDiameter(mascotSide: mascotSide) * 0.06, 10), 26)
    }

    static func statsFrame(hostSize: CGSize, mascotSide: CGFloat, statsHeight: CGFloat = statsDefaultHeight) -> CGRect {
        let mascotTop = (hostSize.height + mascotSide) / 2
        return CGRect(
            x: hostSize.width / 2 - statsWidth / 2,
            y: mascotTop + statsVerticalGap,
            width: statsWidth,
            height: statsHeight
        )
    }

    static func statsPosition(hostSize: CGSize, mascotSide: CGFloat, statsHeight: CGFloat = statsDefaultHeight) -> CGPoint {
        let frame = statsFrame(hostSize: hostSize, mascotSide: mascotSide, statsHeight: statsHeight)
        return CGPoint(x: frame.midX, y: hostSize.height - frame.midY)
    }

    /// The exact screen-space frame occupied by the stats view rendered in a
    /// shared host panel. Consumers such as notification placement must use
    /// this projection instead of rebuilding an approximate frame from the
    /// mascot and a default height.
    static func statsScreenFrame(
        hostFrame: CGRect,
        statsHeight: CGFloat
    ) -> CGRect {
        let localFrame = statsFrame(
            hostSize: hostFrame.size,
            mascotSide: mascotSide(hostSize: hostFrame.size),
            statsHeight: statsHeight
        )
        return CGRect(
            x: hostFrame.minX + localFrame.minX,
            y: hostFrame.minY + localFrame.minY,
            width: localFrame.width,
            height: localFrame.height
        )
    }
}

/// The single mascot-anchored overlay host. Mounted in ONE child panel centered
/// on the mascot (installed by `MascotPanelBuilder`), it renders
/// every space participant `MascotOverlayStore` says is visible. The
/// mascot panel underneath stays visible through the transparent center; this
/// host wraps it, it never replaces the mascot.
///
/// `store.activeOverlays` is the shared surface arbiter's ordered verdict.
struct MascotOverlayHostView: View {
    /// Live mascot-size source. Reading `sizePixels` here (an `@Observable`)
    /// means the ring + host RECOMPUTE as the user resizes the mascot mid-
    /// session, so the ring keeps wrapping it instead of freezing at its
    /// build-time size. `MascotPanelBuilder` injects it.
    let resizeState: MascotOverlayResizeState
    let debugSource: any MascotDebugHUDSource
    let controlInteractionSurface: ControlInteractionSurface
    let agentStatsChannel: AgentStatsDisplayChannel
    let controlFocusSurface: ControlFocusSurface
    let displayState: MascotOverlayDisplayState
    let surfaceDecisionStore: MaskoSurfaceDecisionStore

    @Environment(MascotOverlayStore.self) private var store
    @Environment(AppMenuStore.self) private var appMenuStore

    private var mascotSide: CGFloat { CGFloat(resizeState.sizePixels) }
    private var hostSide: CGFloat { MascotOverlayGeometry.hostSide(mascotSide: mascotSide) }

    var body: some View {
        ZStack {
            StatsHUDView(
                debugSource: debugSource,
                agentStatsChannel: agentStatsChannel,
                controlFocusSurface: controlFocusSurface,
                displayState: displayState,
                surfaceDecisionStore: surfaceDecisionStore
            )
            .frame(width: MascotOverlayGeometry.statsWidth)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            displayState.setStatsContentSize(proxy.size)
                        }
                        .onChange(of: proxy.size) { _, newSize in
                            displayState.setStatsContentSize(newSize)
                        }
                }
            )
            .position(
                MascotOverlayGeometry.statsPosition(
                    hostSize: CGSize(width: hostSide, height: hostSide),
                    mascotSide: mascotSide,
                    statsHeight: displayState.statsContentSize.height
                )
            )

            ForEach(store.activeOverlays) { _ in
                // The menu owns its item/selection state in AppMenuStore.
                AppRadialMenuView(mascotSide: mascotSide)
            }
        }
        .frame(width: hostSide, height: hostSide)
        // Mouse handling is owned by the host PANEL itself (region pass-through
        // driven by its own cursor tracker in MascotPanelBuilder), so it
        // is deterministic and there is no SwiftUI toggle that could fail to
        // reset and leave the panel stealing the mascot's clicks.
        .animation(Motion.standard(), value: store.activeRendererIDs)
    }
}
