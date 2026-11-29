import AppKit

/// A see-through layer over the mascot that draws what the motion analysis
/// says about the clip on screen, at the clip's current time: each part's box
/// and tracked point (feet green, hands blue, props orange, body grey), and
/// the last fit (red cross: the target; yellow dot: where the fitted part is
/// now). For checking precision by eye; off unless an agent turns it on.
///
/// Performance: redraws at 30 fps only while shown; one motion file
/// download per clip, cached.
@MainActor
final class MotionDebugOverlay {
    private let mascotFrame: () -> NSRect?
    private let clock: () -> MascotPlayerRuntime.ClipClock?
    private let fit: () -> (target: CGPoint, spot: CGPoint, label: String)?
    private var panel: NSPanel?
    private var view: MotionDebugView?
    private var timer: Timer?
    private var motions: [String: [String: Any]] = [:]
    private var loading: Set<String> = []
    /// Room around the mascot so a fit target just outside it still shows.
    private static let margin: CGFloat = 80

    init(
        mascotFrame: @escaping () -> NSRect?,
        clock: @escaping () -> MascotPlayerRuntime.ClipClock?,
        fit: @escaping () -> (target: CGPoint, spot: CGPoint, label: String)?
    ) {
        self.mascotFrame = mascotFrame
        self.clock = clock
        self.fit = fit
    }

    var isShown: Bool { panel != nil }

    func show() {
        guard panel == nil else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        let view = MotionDebugView()
        panel.contentView = view
        self.panel = panel
        self.view = view
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
        panel.orderFrontRegardless()
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        view = nil
    }

    private func tick() {
        guard let panel, let view, let frame = mascotFrame() else { return }
        let m = Self.margin
        panel.setFrame(frame.insetBy(dx: -m, dy: -m), display: false)
        view.side = frame.width
        view.margin = m
        if let clock = clock() {
            view.title = "\(clock.edgeId)  t \(String(format: "%.2f", clock.time)) s  ×\(String(format: "%.1f", clock.rate))"
            view.parts = clock.motionUrl.flatMap { parts(at: clock.time, url: $0) } ?? []
        } else {
            view.title = "no clip"
            view.parts = []
        }
        if let fit = fit() {
            view.fitTarget = CGPoint(x: fit.target.x - frame.minX + m, y: fit.target.y - frame.minY + m)
            view.fitSpot = fit.spot
            view.fitLabel = fit.label
        }
        view.needsDisplay = true
    }

    /// Each part's box and point at `time`, from the clip's motion file.
    private func parts(at time: Double, url: String) -> [MotionDebugView.Part]? {
        guard let parts = motions[url] else {
            if !loading.contains(url), let link = URL(string: url) {
                loading.insert(url)
                Task { [weak self] in
                    let data = try? await URLSession.shared.data(from: link).0
                    let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                    await MainActor.run { self?.motions[url] = (json?["parts"] as? [String: Any]) ?? [:] }
                }
            }
            return nil
        }
        return parts.compactMap { name, value in
            guard let part = value as? [String: Any], let role = part["role"] as? String,
                  !["eyes", "mouth", "other", "effect"].contains(role),
                  let track = part["track"] as? [[String: Any]],
                  let sample = Self.sample(track, at: time) else { return nil }
            return MotionDebugView.Part(name: name, role: role, box: sample.box, point: sample.point)
        }
    }

    /// The track at `time`: the nearest visible samples around it, blended.
    static func sample(_ track: [[String: Any]], at time: Double) -> (box: CGRect?, point: CGPoint?)? {
        let visible = track.filter { ($0["state"] as? String ?? "visible") == "visible" && $0["t"] is Double }
        guard let after = visible.firstIndex(where: { ($0["t"] as! Double) >= time }) ?? (visible.isEmpty ? nil : visible.count - 1) else { return nil }
        let b = visible[after]
        let a = after > 0 ? visible[after - 1] : b
        let ta = a["t"] as! Double, tb = b["t"] as! Double
        let k = tb > ta ? CGFloat(min(1, max(0, (time - ta) / (tb - ta)))) : 0
        func box(_ row: [String: Any]) -> CGRect? {
            guard let v = row["box"] as? [Double], v.count == 4 else { return nil }
            return CGRect(x: v[0], y: v[1], width: v[2] - v[0], height: v[3] - v[1])
        }
        func point(_ row: [String: Any]) -> CGPoint? {
            guard let v = row["point"] as? [Double], v.count == 2 else { return nil }
            return CGPoint(x: v[0], y: v[1])
        }
        var blendedBox: CGRect?
        if let ba = box(a), let bb = box(b) {
            blendedBox = CGRect(x: ba.minX + (bb.minX - ba.minX) * k, y: ba.minY + (bb.minY - ba.minY) * k,
                                width: ba.width + (bb.width - ba.width) * k, height: ba.height + (bb.height - ba.height) * k)
        } else { blendedBox = box(b) ?? box(a) }
        var blendedPoint: CGPoint?
        if let pa = point(a), let pb = point(b) {
            blendedPoint = CGPoint(x: pa.x + (pb.x - pa.x) * k, y: pa.y + (pb.y - pa.y) * k)
        } else { blendedPoint = point(b) ?? point(a) }
        return (blendedBox, blendedPoint)
    }
}

/// Draws the parts in picture coordinates (0 to 1 from the top left) over a
/// mascot of `side` points, `margin` points in from the layer's edge.
final class MotionDebugView: NSView {
    struct Part {
        let name: String
        let role: String
        let box: CGRect?
        let point: CGPoint?
    }

    var side: CGFloat = 200
    var margin: CGFloat = 0
    var parts: [Part] = []
    var title = ""
    var fitTarget: CGPoint?
    var fitSpot: CGPoint?
    var fitLabel = ""

    private func toView(_ p: CGPoint) -> CGPoint {
        CGPoint(x: margin + p.x * side, y: margin + (1 - p.y) * side)
    }

    private static func color(_ role: String) -> NSColor {
        switch role {
        case "touches_ground": return .systemGreen
        case "points": return .systemBlue
        case "held_prop", "prop": return .systemOrange
        default: return .systemGray
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.5).setStroke()
        let frame = NSBezierPath(rect: NSRect(x: margin, y: margin, width: side, height: side))
        frame.setLineDash([4, 4], count: 2, phase: 0)
        frame.stroke()
        let font = NSFont.monospacedSystemFont(ofSize: 9, weight: .medium)
        for part in parts {
            let color = Self.color(part.role)
            if let box = part.box {
                let a = toView(CGPoint(x: box.minX, y: box.maxY))
                let rect = NSRect(x: a.x, y: a.y, width: box.width * side, height: box.height * side)
                color.setStroke()
                let path = NSBezierPath(rect: rect)
                path.lineWidth = 1.5
                path.stroke()
                (part.name as NSString).draw(at: NSPoint(x: rect.minX, y: rect.maxY + 1),
                                             withAttributes: [.font: font, .foregroundColor: color])
            }
            if let point = part.point {
                let p = toView(point)
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)).fill()
            }
        }
        if let target = fitTarget {
            NSColor.systemRed.setStroke()
            let cross = NSBezierPath()
            cross.move(to: NSPoint(x: target.x - 10, y: target.y)); cross.line(to: NSPoint(x: target.x + 10, y: target.y))
            cross.move(to: NSPoint(x: target.x, y: target.y - 10)); cross.line(to: NSPoint(x: target.x, y: target.y + 10))
            cross.lineWidth = 2
            cross.stroke()
            if let spot = fitSpot {
                let p = toView(spot)
                NSColor.systemYellow.setFill()
                NSBezierPath(ovalIn: NSRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)).fill()
                let off = hypot(p.x - target.x, p.y - target.y)
                ("fit \(fitLabel): \(Int(off)) pt off" as NSString).draw(
                    at: NSPoint(x: margin, y: margin - 14),
                    withAttributes: [.font: font, .foregroundColor: NSColor.systemYellow])
            }
        }
        (title as NSString).draw(at: NSPoint(x: margin, y: margin + side + 4),
                                 withAttributes: [.font: font, .foregroundColor: NSColor.white])
    }
}
