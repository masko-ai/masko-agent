import Foundation

// MARK: - Animation Config (from canvas export)

struct MaskoAnimationConfig: Codable {
    let version: String
    let name: String
    let initialNode: String
    let autoPlay: Bool
    let nodes: [MaskoAnimationNode]
    var edges: [MaskoAnimationEdge]
    let inputs: [MaskoAnimationInput]?
    let physics: PhysicsConfig?
    let presentation: MascotPresentationConfig?

    init(
        version: String,
        name: String,
        initialNode: String,
        autoPlay: Bool,
        nodes: [MaskoAnimationNode],
        edges: [MaskoAnimationEdge],
        inputs: [MaskoAnimationInput]?,
        physics: PhysicsConfig?,
        presentation: MascotPresentationConfig? = nil
    ) {
        self.version = version
        self.name = name
        self.initialNode = initialNode
        self.autoPlay = autoPlay
        self.nodes = nodes
        self.edges = edges
        self.inputs = inputs
        self.physics = physics
        self.presentation = presentation
    }
}

extension MaskoAnimationConfig {
    /// The deterministic visual reference for one mascot runtime: the initial
    /// pose's main loop, the one the player starts on. Initial media
    /// preloading, readiness, the window and surface placement use this exact
    /// edge so their definition of the mascot's resting artwork cannot drift
    /// apart.
    var canonicalInitialLoopEdge: MaskoAnimationEdge? {
        Self.mainLoopEdge(among: edges.filter {
            $0.source == initialNode
                && $0.target == initialNode
                && $0.isLoop
        })
    }

    /// A pose's main loop among its clips back to itself: the first playable
    /// one without a condition. When every clip has one, the first playable
    /// clip, then the first clip.
    static func mainLoopEdge(among clips: [MaskoAnimationEdge]) -> MaskoAnimationEdge? {
        let playable = clips.filter { $0.videos.hevc != nil }
        return playable.first { clip in
            if let groups = clip.conditionGroups, !groups.isEmpty {
                return groups.allSatisfy(\.isEmpty)
            }
            return (clip.conditions ?? []).isEmpty
        }
            ?? playable.first
            ?? clips.first
    }
}

struct MascotPresentationConfig: Codable {
    let naturalFacing: MascotNaturalFacing?
}

enum MascotNaturalFacing: String, Codable {
    case left
    case neutral
    case right
}

struct PhysicsConfig: Codable {
    let gravity: Double
    let bounce: Double?
    let motion: MotionConfig?
}

/// Per-mascot accelerometer configuration. Basic tilt drift has an app-level
/// default when the user enables Motion; mascots can override or disable it
/// here. Slap and shake remain mascot opt-in because they route into authored
/// graph reactions.
struct MotionConfig: Codable {
    let tiltDrift: MotionTiltDrift?
    let slap: MotionSlap?
    let shake: MotionShake?
}

/// Continuous horizontal/vertical drift driven by the laptop tilt.
struct MotionTiltDrift: Codable {
    let enabled: Bool?
    /// Which axes respond. Accepts "x", "y", or both. Defaults to ["x"].
    let axes: [String]?
    /// Dead zone: gravity component magnitude below this is ignored.
    /// 0 = hair-trigger, 0.5 = only moderate tilts register.
    let threshold: Double?
    /// Points/sec drift at full 1g tilt. When omitted, the runtime uses a
    /// screen-relative app default.
    let strength: Double?
    /// Low-pass smoothing coefficient 0..1. Higher = smoother/lazier.
    let smoothing: Double?
    /// If true, mascot drifts TOWARD the high side (anti-gravity feel).
    let invert: Bool?
}

/// Discrete impact trigger. Publishes raw `motion::slapped` and
/// `motion::slapMagnitude` facts. System apps should normally map those facts
/// to graph-facing `action::*` requests such as `action::boop`; direct canvas
/// use is kept for legacy/internal graphs.
struct MotionSlap: Codable {
    let enabled: Bool?
    /// Minimum g-force to register as a slap. 1.2 is a light tap.
    let threshold: Double?
    /// Seconds between consecutive triggers.
    let cooldown: Double?
}

/// Multi-peak shake detection. Fires `motion::shaken` after `minPeaks`
/// spikes within `windowSec` and publishes `motion::shakeIntensity`
/// (peak average g).
struct MotionShake: Codable {
    let enabled: Bool?
    /// Per-peak g-force threshold.
    let peakThreshold: Double?
    /// Number of peaks within window to constitute a shake.
    let minPeaks: Int?
    /// Rolling window length in seconds.
    let windowSec: Double?
    /// Seconds to suppress further triggers after one fires.
    let cooldown: Double?
}

struct MaskoAnimationNode: Codable, Identifiable {
    let id: String
    let name: String
    let transparentThumbnailUrl: String?
    /// Durable identity of this pose on the server. The thumbnail URL is a
    /// playback convenience and expires; this id is what a saved version
    /// keeps. Optional because installed runtime configs do not carry it.
    var assetId: String?
}

struct MaskoAnimationEdge: Codable, Identifiable {
    let id: String
    let source: String       // node ID, or "*" for Any State edges
    let target: String
    let isLoop: Bool
    let duration: Double
    /// Flat AND-only condition list. Kept for backward compatibility with existing canvas JSONs.
    /// When `conditionGroups` is a non-empty list it takes precedence and this field is ignored.
    var conditions: [MaskoAnimationCondition]?
    /// OR-between-groups, AND-within-group condition matrix (Phase 1 planned feature).
    /// Evaluation: edge fires when ANY group has ALL its conditions satisfied.
    /// Backward compatible: a single group [[c1, c2]] behaves identically to [c1, c2].
    /// Empty groups are dropped; when every group is empty the edge has no conditions.
    /// When nil or empty, the flat `conditions` array is used (AND-only, existing behaviour).
    var conditionGroups: [[MaskoAnimationCondition]]?
    let videos: MaskoAnimationVideos
    /// Durable identity of this animation on the server. See
    /// ``MaskoAnimationNode/assetId``.
    var videoAssetId: String?
    let priority: Double?    // Any finite number, fractions allowed: higher = checked first
    let speed: Double?       // Playback rate (defaults to 1.0)
    let sound: EdgeSound?    // Optional sound to play on this edge
    let movement: EdgeMovement?
    /// What happens in this clip and when, read from its video by Masko
    /// (`include=motion.timeline`). Nil for clips not analysed.
    var motionTimeline: MascotMotionTimeline? = nil
    /// A signed link to the clip's whole motion: where each part is over
    /// time (`include=motion`). Read on demand, for pointing.
    var motionUrl: String? = nil

    /// How the window moves while this clip plays: the canvas's own
    /// movement, else, for a clip that walks in place, its `travel`, so the
    /// foot on the ground stays still on the screen.
    var effectiveMovement: EdgeMovement? {
        if let movement { return movement }
        guard let travel = motionTimeline?.travel, travel.count >= 2 else { return nil }
        let rate = max(speed ?? 1, 0.01)
        return EdgeMovement(
            vx: nil, vy: nil, vxFrom: nil, vyFrom: nil, easing: nil,
            keyframes: travel.map { MovementKeyframe(t: $0.t / rate, x: $0.x, y: 0, smooth: false) }
        )
    }

    /// The movement for the clip as it actually plays, at `rate` times its
    /// file's speed (the edge's speed and any tempo together). A travel read
    /// from the clip is timed to the playing clip, so the feet stay planted
    /// at any rate; a movement the canvas wrote keeps its own timing.
    func movement(playingAt rate: Double) -> EdgeMovement? {
        if let movement { return movement }
        guard let travel = motionTimeline?.travel, travel.count >= 2 else { return nil }
        let rate = max(rate, 0.01)
        return EdgeMovement(
            vx: nil, vy: nil, vxFrom: nil, vyFrom: nil, easing: nil,
            keyframes: travel.map { MovementKeyframe(t: $0.t / rate, x: $0.x, y: 0, smooth: false) }
        )
    }

    /// How far one play of the clip carries the mascot, in mascot widths,
    /// positive to the right. Zero for a clip that does not walk.
    var travelPerPlay: Double {
        guard let travel = motionTimeline?.travel, let first = travel.first, let last = travel.last else { return 0 }
        return last.x - first.x
    }
}

/// A clip's timeline, as Masko's motion analysis reads it.
struct MascotMotionTimeline: Codable, Equatable {
    struct Travel: Codable, Equatable { let t: Double; let x: Double }
    struct Moment: Codable, Equatable { let t: Double; let name: String; let part: String? }
    struct Facing: Codable, Equatable { let start: Double; let end: Double; let facing: String }
    let travel: [Travel]?
    let moments: [Moment]?
    let facing: [Facing]?
}

struct MovementKeyframe: Codable {
    let t: Double      // time in seconds
    let x: Double      // position in mascot-size units (relative to start)
    let y: Double      // position in mascot-size units (negative = up)
    let smooth: Bool    // true = smoothstep, false = linear
}

struct EdgeMovement: Codable {
    let vx: Double?
    let vy: Double?
    let vxFrom: Double?
    let vyFrom: Double?
    let easing: MovementEasing?
    let keyframes: [MovementKeyframe]?
}

enum MovementEasing: Codable {
    case preset(String)
    case custom([Double])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let name = try? container.decode(String.self) {
            self = .preset(name)
        } else if let points = try? container.decode([Double].self) {
            guard points.count == 4 else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Easing array must have 4 values [x1, y1, x2, y2]"
                )
            }
            self = .custom(points)
        } else {
            throw DecodingError.typeMismatch(
                MovementEasing.self,
                .init(codingPath: decoder.codingPath, debugDescription: "Expected String or [Double]")
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .preset(let name): try container.encode(name)
        case .custom(let points): try container.encode(points)
        }
    }

    var controlPoints: (Double, Double, Double, Double) {
        switch self {
        case .preset(let name):
            switch name {
            case "easeIn": return (0.42, 0, 1, 1)
            case "easeOut": return (0, 0, 0.58, 1)
            case "easeInOut": return (0.42, 0, 0.58, 1)
            case "linear": return (0, 0, 1, 1)
            default: return (0, 0, 1, 1)
            }
        case .custom(let pts): return (pts[0], pts[1], pts[2], pts[3])
        }
    }
}

struct EdgeSound: Codable {
    let url: String?         // URL to audio file (mp3/wav/m4a); without one the edge plays no sound
    let loop: Bool?          // If true, loops while in this state (default: false)
    let volume: Double?      // 0.0 - 1.0 (default: 1.0)
}

struct MaskoAnimationCondition: Codable {
    let input: String
    let op: String         // defaults to "=="
    let value: ConditionValue  // defaults to .bool(true)

    enum CodingKeys: String, CodingKey {
        case input, op, value
    }

    init(input: String, op: String = "==", value: ConditionValue = .bool(true)) {
        self.input = input
        self.op = op
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        input = try container.decode(String.self, forKey: .input)
        op = try container.decodeIfPresent(String.self, forKey: .op) ?? "=="
        value = try container.decodeIfPresent(ConditionValue.self, forKey: .value) ?? .bool(true)
    }
}

enum ConditionValue: Codable {
    case bool(Bool)
    case number(Double)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else {
            throw DecodingError.typeMismatch(
                ConditionValue.self,
                .init(codingPath: decoder.codingPath, debugDescription: "Expected Bool or Number")
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let b): try container.encode(b)
        case .number(let n): try container.encode(n)
        }
    }

    var boolValue: Bool {
        switch self {
        case .bool(let b): b
        case .number(let n): n != 0
        }
    }

    var doubleValue: Double {
        switch self {
        case .bool(let b): b ? 1 : 0
        case .number(let n): n
        }
    }
}

struct MaskoAnimationInput: Codable {
    let name: String
    let type: String       // "boolean", "number", "trigger"
    let defaultValue: ConditionValue
    let system: Bool?

    enum CodingKeys: String, CodingKey {
        case name, type, system
        case defaultValue = "default"
    }
}

struct MaskoAnimationVideos: Codable {
    let webm: String?
    let hevc: String?
}
