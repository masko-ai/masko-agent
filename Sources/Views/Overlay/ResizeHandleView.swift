import SwiftUI
import AppKit

enum OverlaySize: Int, CaseIterable {
    case small = 100
    case medium = 150
    case large = 200
    case extraLarge = 300
    case huge = 500

    static let minimumCustomPixels = 50
    static let maximumCustomPixels = 720
    static let resizeHandleHitTestPixels: CGFloat = 44

    /// The size's name in analytics properties.
    var analyticsName: String {
        switch self {
        case .small: "small"
        case .medium: "medium"
        case .large: "large"
        case .extraLarge: "extra_large"
        case .huge: "huge"
        }
    }
}

enum MascotResizeDrag {
    static func pixels(
        startSize: Int,
        startPoint: NSPoint,
        currentPoint: NSPoint
    ) -> Int {
        let deltaX = currentPoint.x - startPoint.x
        // In macOS screen coordinates, Y increases upward. Dragging down
        // therefore produces a positive resize delta.
        let deltaY = -(currentPoint.y - startPoint.y)
        let delta = max(deltaX, deltaY)
        return max(
            OverlaySize.minimumCustomPixels,
            min(OverlaySize.maximumCustomPixels, startSize + Int(delta))
        )
    }
}

/// The grip drawn in the mascot's bottom-right corner while resize mode is
/// on: a dark triangle with rounded corners and a thin white edge, so it
/// reads on any wallpaper.
///
/// ``OverlayPanel`` owns the drag at the panel boundary. This view exists so
/// the corner is not part of the window's drag region: the mascot panel is
/// movable by its background, and without a view here that says
/// `mouseDownCanMoveWindow == false`, macOS moves the whole window before
/// the panel ever sees the click.
struct ResizeHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> ResizeHandleNSView {
        ResizeHandleNSView()
    }

    func updateNSView(_ nsView: ResizeHandleNSView, context: Context) {}

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: ResizeHandleNSView,
        context: Context
    ) -> CGSize? {
        CGSize(
            width: OverlaySize.resizeHandleHitTestPixels,
            height: OverlaySize.resizeHandleHitTestPixels
        )
    }
}

final class ResizeHandleNSView: NSView {
    /// The dial's chip fill (AppRadialMenuView).
    private static let fillColor = NSColor(red: 0.086, green: 0.078, blue: 0.063, alpha: 1)
    private var trackingArea: NSTrackingArea?
    private var showsResizeCursor = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override var isOpaque: Bool { false }

    // OverlayPanel handles the press before AppKit dispatches it; never let
    // a stray event travel up to the window either.
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !showsResizeCursor else { return }
        showsResizeCursor = true
        Self.resizeCursor.push()
    }

    override func mouseExited(with event: NSEvent) {
        popResizeCursor()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { popResizeCursor() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func popResizeCursor() {
        guard showsResizeCursor else { return }
        showsResizeCursor = false
        NSCursor.pop()
    }

    private static var resizeCursor: NSCursor {
        if #available(macOS 15.0, *) {
            return NSCursor.frameResize(position: .bottomRight, directions: .all)
        }
        return NSCursor.crosshair
    }

    override func draw(_ dirtyRect: NSRect) {
        // A solid triangle filling the corner, its corners rounded. AppKit's
        // origin is bottom-left, so the right angle sits at (maxX, minY).
        let inset: CGFloat = 7
        let side: CGFloat = 22
        let radius: CGFloat = 4
        let corner = CGPoint(x: bounds.maxX - inset, y: bounds.minY + inset)
        let top = CGPoint(x: corner.x, y: corner.y + side)
        let left = CGPoint(x: corner.x - side, y: corner.y)
        let path = NSBezierPath()
        path.move(to: CGPoint(x: corner.x, y: corner.y + side / 2))
        path.appendArc(from: corner, to: left, radius: radius)
        path.appendArc(from: left, to: top, radius: radius)
        path.appendArc(from: top, to: corner, radius: radius)
        path.close()

        Self.fillColor.setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.85).setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }
}
