import AppKit
import Foundation

/// Moves the mascot on screen for an agent and fits its animations onto
/// things there. Everything comes from the canvas and its motion analysis:
/// which loop travels which way (walks), and where each part of a clip is at
/// each moment (a hand's touch, feet landing). A mascot needs no special
/// input names.
///
/// Positions in AppKit screen coordinates (bottom-left origin); tools convert
/// from screenshot points first.
@MainActor
final class MascotDirector {
    /// A loop that carries the mascot sideways, and the input that starts it.
    struct Walk: Equatable {
        let input: String
        /// The walking node; the window only moves once the mascot is in it.
        var node: String = ""
        /// Mascot widths per second at 1×, positive to the right.
        let speed: Double
        /// One pass of its loop at 1×, in seconds.
        var loopSeconds: Double = 4
    }

    /// A part of an animation at a moment, to put on something on screen:
    /// the clip into the animation's pose, the time in it and the part (nil:
    /// the whole mascot).
    struct Fit: Equatable {
        let input: String
        let node: String
        let edgeId: String
        let time: Double
        let part: String?
        let moment: String?
        let motionUrl: String?
    }

    enum Outcome: Equatable {
        case moved(walked: Bool, to: CGPoint)
        case noMascot
    }

    enum Performance: Equatable {
        case played(walked: Bool, animation: String, part: String?, moment: String?)
        case noMascot
        case noAnimation
        /// The animation has no such moment; these are the ones it has.
        case noMoment([String])
    }

    /// Seconds a long walk aims to take; it speeds up to reach it.
    static let walkTargetSeconds: Double = 4
    /// The fastest a walk plays: its steps, and so its travel, at this rate.
    static let maxWalkRate: Double = 3
    /// A move longer than this share of the mascot's width is walked.
    static let walkThreshold: CGFloat = 0.15
    /// How long the mascot may take to reach a walk's pose.
    static let walkStartTimeout: TimeInterval = 6
    /// How long an animation may take to reach its pose after a walk.
    static let poseTimeout: TimeInterval = 14

    private let frame: () -> NSRect?
    private let config: () -> MaskoAnimationConfig?
    private let glide: (CGPoint, TimeInterval) -> CGPoint?
    /// Sets a canvas input; the speed (1 = as made) plays its clips faster.
    private let setInput: (String, Bool, Double?) -> Void
    /// The node the mascot is in now, as the player last arrived.
    private let pose: () -> String?
    /// Bumped by every new move, so an older one stops where it is.
    private var generation = 0
    /// The animation still held from the last `perform`.
    private var heldInput: String?
    /// The last fit, for the motion debug view: the target and where the
    /// fitted part is in the picture (0 to 1 from the top left).
    private(set) var lastFit: (target: CGPoint, spot: CGPoint, label: String)?

    init(
        frame: @escaping () -> NSRect?,
        config: @escaping () -> MaskoAnimationConfig?,
        glide: @escaping (CGPoint, TimeInterval) -> CGPoint?,
        setInput: @escaping (String, Bool, Double?) -> Void,
        pose: @escaping () -> String? = { nil }
    ) {
        self.frame = frame
        self.config = config
        self.glide = glide
        self.setInput = setInput
        self.pose = pose
    }

    // MARK: - What the canvas can do (pure)

    /// The input whose `== true` condition leads into `node`.
    static func enteringInput(of node: String, in config: MaskoAnimationConfig) -> String? {
        for edge in config.edges where edge.target == node && edge.source != node {
            let groups = (edge.conditionGroups?.isEmpty == false) ? edge.conditionGroups! : [edge.conditions ?? []]
            for condition in groups.flatMap({ $0 }) where condition.op == "==" {
                if case .bool(true) = condition.value,
                   condition.input.hasPrefix("action::") || condition.input.hasPrefix("behavior::") {
                    return condition.input
                }
            }
        }
        return nil
    }

    /// The canvas's walks: loops whose clip travels, right and left.
    static func walks(in config: MaskoAnimationConfig) -> (right: Walk?, left: Walk?) {
        var right: Walk?
        var left: Walk?
        for edge in config.edges where edge.isLoop && edge.duration > 0 {
            let travel = edge.travelPerPlay
            guard abs(travel) >= 0.05, let input = enteringInput(of: edge.target, in: config) else { continue }
            let walk = Walk(
                input: input, node: edge.target, speed: travel * (edge.speed ?? 1) / edge.duration,
                loopSeconds: edge.duration / max(edge.speed ?? 1, 0.01)
            )
            if travel > 0, right == nil { right = walk }
            if travel < 0, left == nil { left = walk }
        }
        return (right, left)
    }

    /// The moods an agent may play besides actions: the canvas's own
    /// celebrate, working pose and the like. Rest, being held or falling stay
    /// the system's.
    static let playableBehaviors: [MascotBehaviorFamily] = [.celebrate, .working, .attention, .waiting, .focus, .error]

    /// The animations an agent can play: the canvas's actions (not tool
    /// reactions) and its playable behaviors, by plain name.
    static func animations(in config: MaskoAnimationConfig) -> [String] {
        let names = MascotCanvasInput.names(in: config)
        let actions = names
            .filter {
                $0.hasPrefix(MascotCanvasInput.Action.prefix) && !$0.hasPrefix("action::tool:")
                    && $0 != WhatsNewTalk.holdInput
            }
            .map(MascotCanvasInput.Action.rawName(from:))
        let behaviors = playableBehaviors.filter { names.contains($0.inputName) && !clips(into: $0.inputName, in: config).isEmpty }.map(\.rawValue)
        return Array(Set(actions + behaviors)).sorted()
    }

    /// The tools and MCP servers the canvas has its own animation for, by
    /// the name after `action::tool:`. Pure.
    static func toolAnimations(in config: MaskoAnimationConfig) -> [String] {
        let prefix = "action::tool:"
        return MascotCanvasInput.names(in: config)
            .filter { $0.hasPrefix(prefix) }
            .map { String($0.dropFirst(prefix.count)) }
            .sorted()
    }

    /// The canvas input an agent's animation name plays: an action, else a
    /// playable behavior. Nil when the canvas has neither.
    static func inputName(for animation: String, in config: MaskoAnimationConfig) -> String? {
        let raw = MascotCanvasInput.Action.rawName(from: animation)
        let action = MascotCanvasInput.Action.inputName(for: raw)
        if !clips(into: action, in: config).isEmpty { return action }
        if let family = MascotBehaviorFamily(rawValue: raw.replacingOccurrences(of: "behavior::", with: "")),
           playableBehaviors.contains(family), !clips(into: family.inputName, in: config).isEmpty {
            return family.inputName
        }
        return nil
    }

    /// An input's plain name, as an agent writes it.
    static func plainName(_ input: String) -> String {
        input.replacingOccurrences(of: MascotCanvasInput.Action.prefix, with: "").replacingOccurrences(of: "behavior::", with: "")
    }

    /// The clips that lead into an animation's pose, the clip into it first.
    static func clips(into input: String, in config: MaskoAnimationConfig) -> [MaskoAnimationEdge] {
        let edges = config.edges.filter { $0.source != "*" && enteringInput(of: $0.target, in: config) == input }
        return edges.filter { $0.source != $0.target } + edges.filter { $0.source == $0.target }
    }

    /// Every moment an animation's clips name.
    static func moments(of input: String, in config: MaskoAnimationConfig) -> [String] {
        var names: [String] = []
        for edge in clips(into: input, in: config) {
            for moment in edge.motionTimeline?.moments ?? [] where !names.contains(moment.name) { names.append(moment.name) }
        }
        return names
    }

    /// What to fit for `input`: the moment asked for; else, with a part,
    /// where that part is once the pose is reached; else the clip's first
    /// moment and the part it names; else the whole mascot in the pose.
    static func fit(_ input: String, part: String?, moment: String?, in config: MaskoAnimationConfig) -> Fit? {
        let clips = clips(into: input, in: config)
        guard let into = clips.first else { return nil }
        func make(_ edge: MaskoAnimationEdge, _ time: Double, _ part: String?, _ moment: String?) -> Fit {
            Fit(input: input, node: edge.target, edgeId: edge.id, time: time, part: part, moment: moment, motionUrl: edge.motionUrl)
        }
        if let moment {
            for edge in clips {
                if let found = edge.motionTimeline?.moments?.first(where: { $0.name == moment }) {
                    return make(edge, found.t, part ?? found.part, moment)
                }
            }
            return nil
        }
        if let part { return make(into, into.duration, part, nil) }
        for edge in clips {
            if let first = edge.motionTimeline?.moments?.first { return make(edge, first.t, first.part, first.name) }
        }
        return make(into, into.duration, nil, nil)
    }

    /// The same animation facing the other way, by name (pointRight and
    /// pointLeft), when the canvas has it.
    static func mirrored(_ input: String, in config: MaskoAnimationConfig) -> String? {
        for (from, to) in [("Right", "Left"), ("Left", "Right"), ("right", "left"), ("left", "right")] where input.contains(from) {
            let other = input.replacingOccurrences(of: from, with: to)
            if !clips(into: other, in: config).isEmpty { return other }
        }
        return nil
    }

    // MARK: - Geometry (pure)

    /// A screenshot point (top-left origin of the main display) in AppKit
    /// screen coordinates (bottom-left origin).
    static func appKitPoint(fromTopLeft point: CGPoint, mainScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: mainScreenHeight - point.y)
    }

    /// Where the mascot window goes so a spot of its picture (`fraction`,
    /// 0 to 1 from the top left) lands on `target`.
    static func origin(placing fraction: CGPoint, at target: CGPoint, side: CGFloat) -> CGPoint {
        CGPoint(x: target.x - fraction.x * side, y: target.y - (1 - fraction.y) * side)
    }

    /// Where the window goes to stand just beside `target`: on its left when
    /// there is room, else on its right, kept on the screen.
    static func origin(beside target: CGPoint, side: CGFloat, visible: CGRect) -> CGPoint {
        let left = target.x - side * 1.05
        let x = left >= visible.minX ? left : target.x + side * 0.05
        let y = min(max(target.y - side / 2, visible.minY), visible.maxY - side)
        return CGPoint(x: x, y: y)
    }

    /// The rate a walk plays at so it takes about `walkTargetSeconds`, never
    /// slower than made, at most `maxWalkRate`.
    static func walkRate(secondsAtNormalSpeed seconds: Double) -> Double {
        min(maxWalkRate, max(1, seconds / walkTargetSeconds))
    }

    /// How many passes of a walk loop end closest to a distance, at least
    /// one: a released loop finishes its pass, so a walk stops on whole passes.
    static func passes(distance: Double, perPass: Double) -> Int {
        guard perPass > 0.5 else { return 1 }
        return max(1, Int((abs(distance) / perPass).rounded()))
    }

    /// Glide time when there is no walk: never a jump, never a crawl.
    static func glideDuration(distance: CGFloat) -> TimeInterval {
        min(1.2, max(0.3, Double(distance) / 900))
    }

    /// Time to settle what is left after a walk: about 150 pt a second.
    static func settleDuration(distance: CGFloat) -> TimeInterval {
        min(1.5, max(0.3, Double(distance) / 150))
    }

    // MARK: - Moving

    /// Moves the mascot so its centre is at `center`. Answers where it ended.
    func move(center: CGPoint) async -> Outcome {
        guard let frame = frame() else { return .noMascot }
        let side = frame.width
        let origin = CGPoint(x: center.x - side / 2, y: center.y - side / 2)
        let walked = await travel(toOrigin: origin)
        let end = self.frame() ?? NSRect(origin: origin, size: CGSize(width: side, height: side))
        return .moved(walked: walked, to: CGPoint(x: end.midX, y: end.midY))
    }

    /// Plays `input` and, with a target, first walks the mascot so the fitted
    /// part lands on it at the moment (with nothing to fit, it stands beside
    /// it). Answers once the pose is reached; held `hold` seconds, then let go.
    func perform(_ input: String, at target: CGPoint?, part: String?, moment: String?, hold: TimeInterval) async -> Performance {
        guard let frame = frame() else { return .noMascot }
        guard let config = config(), !Self.clips(into: input, in: config).isEmpty else { return .noAnimation }
        let side = frame.width
        var walked = false
        var played = input
        var fitted: Fit?
        if let target {
            guard var fit = Self.fit(input, part: part, moment: moment, in: config) else {
                return .noMoment(Self.moments(of: input, in: config))
            }
            let visible = (NSScreen.screens.first { $0.frame.contains(target) } ?? NSScreen.main)?.visibleFrame ?? .infinite
            var origin = Self.origin(placing: await spot(of: fit), at: target, side: side)
            // Off the screen? The same animation facing the other way fits.
            if origin.x < visible.minX - side * 0.25 || origin.x + side > visible.maxX + side * 0.25,
               let other = Self.mirrored(input, in: config),
               let otherFit = Self.fit(other, part: part, moment: moment, in: config) {
                fit = otherFit
                played = other
                origin = Self.origin(placing: await spot(of: otherFit), at: target, side: side)
            }
            if fit.part == nil && fit.moment == nil {
                origin = Self.origin(beside: target, side: side, visible: visible)
            } else {
                let label = [fit.part, fit.moment].compactMap { $0 }.joined(separator: " at ")
                lastFit = (target, await spot(of: fit), label.isEmpty ? "whole" : label)
            }
            fitted = fit
            walked = await travel(toOrigin: origin)
        } else {
            releaseHeld()
            generation += 1
        }
        let token = generation
        setInput(played, true, nil)
        heldInput = played
        let node = fitted?.node ?? Self.clips(into: played, in: config).first?.target ?? ""
        _ = await waitForPose(node, token: token, timeout: Self.poseTimeout)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(hold, 0.5) * 1_000_000_000))
            guard let self, self.generation == token, self.heldInput == played else { return }
            self.releaseHeld()
        }
        return .played(walked: walked, animation: Self.plainName(played), part: fitted?.part, moment: fitted?.moment)
    }

    /// Walks sideways when the canvas has a walk that way and the way is
    /// long, then settles the rest. Returns whether it walked.
    private func travel(toOrigin target: CGPoint) async -> Bool {
        releaseHeld()
        generation += 1
        let token = generation
        guard let start = frame() else { return false }
        let side = start.width
        let dx = target.x - start.origin.x
        var walked = false
        if abs(dx) > side * Self.walkThreshold, let config = config(),
           let walk = dx > 0 ? Self.walks(in: config).right : Self.walks(in: config).left {
            walked = true
            await walkLeg(walk, toX: target.x, side: side, token: token)
        }
        guard generation == token, let now = frame() else { return walked }
        let distance = hypot(target.x - now.origin.x, target.y - now.origin.y)
        let seconds = walked ? Self.settleDuration(distance: distance) : Self.glideDuration(distance: distance)
        _ = glide(target, seconds)
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        return walked
    }

    /// One walk toward `toX`: the player carries the window with the feet,
    /// pass by pass; the walk is let go during the pass that ends closest to
    /// the target, then waited out.
    private func walkLeg(_ walk: Walk, toX: CGFloat, side: CGFloat, token: Int) async {
        guard let start = frame() else { return }
        let dx = toX - start.origin.x
        let normal = Double(abs(dx)) / (abs(walk.speed) * Double(side))
        let rate = Self.walkRate(secondsAtNormalSpeed: normal)
        let passSeconds = walk.loopSeconds / rate
        setInput(walk.input, true, rate)
        let arrived = await waitForPose(walk.node, token: token, timeout: Self.walkStartTimeout / rate + 4)
        guard generation == token else { return }
        let count = Self.passes(distance: Double(abs(dx)), perPass: abs(walk.speed) * walk.loopSeconds * Double(side))
        // Let go a little into the last pass: it plays to its end.
        let hold = arrived ? (Double(count - 1) + 0.15) * passSeconds : Double(count) * passSeconds
        try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
        setInput(walk.input, false, nil)
        await waitUntilStill(token: token)
    }

    // MARK: - Waiting and reading

    private func releaseHeld() {
        guard let held = heldInput else { return }
        setInput(held, false, nil)
        heldInput = nil
    }

    /// Waits until the mascot is in `node`, so the window never moves while
    /// it still shows another pose. False when it timed out or was overtaken.
    private func waitForPose(_ node: String, token: Int, timeout: TimeInterval) async -> Bool {
        guard !node.isEmpty else { return true }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, generation == token {
            if pose() == node { return true }
            try? await Task.sleep(nanoseconds: 33_000_000)
        }
        return generation == token && pose() == node
    }

    /// Waits until the window stops moving (the walk ended its pass), at
    /// most a few seconds.
    private func waitUntilStill(token: Int) async {
        var last = frame()?.origin.x
        var stillFor = 0.0
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline, generation == token, stillFor < 0.4 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            let now = frame()?.origin.x
            stillFor = (now != nil && last != nil && abs(now! - last!) < 0.5) ? stillFor + 0.1 : 0
            last = now
        }
    }

    /// The part a moment means when it names none: feet for a landing or
    /// a takeoff, a pointing hand for a touch. Pure.
    static func impliedPart(for moment: String?, in parts: [String: Any]) -> String? {
        let role: String
        switch moment {
        case "landing", "takeoff": role = "touches_ground"
        case "touch": role = "points"
        default: return nil
        }
        return parts.keys.sorted().first { ((parts[$0] as? [String: Any])?["role"] as? String) == role }
    }

    /// Where the fitted part is in the picture at the fitted time (0 to 1
    /// from the top left), from the clip's motion file: its tracked point,
    /// else the middle of its box; the middle of the picture when unknown.
    private func spot(of fit: Fit) async -> CGPoint {
        guard let link = fit.motionUrl, let url = URL(string: link),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let parts = json["parts"] as? [String: Any],
              let track = (parts[fit.part ?? Self.impliedPart(for: fit.moment, in: parts) ?? "whole"] as? [String: Any])?["track"] as? [[String: Any]] else {
            return CGPoint(x: 0.5, y: 0.5)
        }
        let samples = track.compactMap { row -> (Double, CGPoint)? in
            guard let t = row["t"] as? Double else { return nil }
            if let point = row["point"] as? [Double], point.count == 2 { return (t, CGPoint(x: point[0], y: point[1])) }
            if let box = row["box"] as? [Double], box.count == 4 { return (t, CGPoint(x: (box[0] + box[2]) / 2, y: (box[1] + box[3]) / 2)) }
            return nil
        }
        return samples.min { abs($0.0 - fit.time) < abs($1.0 - fit.time) }?.1 ?? CGPoint(x: 0.5, y: 0.5)
    }
}
