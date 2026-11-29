import Foundation

enum MascotBehaviorFamily: String, CaseIterable, Codable {
    case rest
    case attention
    case working
    case focus
    case celebrate
    case error
    case waiting
    case pointerHover
    case heldContact
    case heldShake
    case falling
    case ambient
    case rhythm

    var inputName: String {
        MascotCanvasInput.Behavior.inputName(for: self)
    }
}

enum MascotInputMode: String, Equatable, Codable {
    case background
    case exclusive
    case interrupt
}

enum MascotBehaviorLoopExitMode: String, Equatable, Codable {
    case afterLoop
    case immediate
}

enum MascotRoutingDelivery: String, Equatable, Codable {
    case settled
    case responsive
    case reflex
    case forced
}

enum MascotGraphEntryMode: String, Equatable, Codable {
    case followPath
    case startEntryTransition
    case startTargetLoop
}

struct MascotRoutingPolicy: Equatable, Codable {
    var delivery: MascotRoutingDelivery
    var entry: MascotGraphEntryMode

    static let settledPath = MascotRoutingPolicy(delivery: .settled, entry: .followPath)
    static let responsivePath = MascotRoutingPolicy(delivery: .responsive, entry: .followPath)

    init(
        delivery: MascotRoutingDelivery = .settled,
        entry: MascotGraphEntryMode = .followPath
    ) {
        self.delivery = delivery
        self.entry = entry
    }

    init(loopExitMode: MascotBehaviorLoopExitMode) {
        switch loopExitMode {
        case .afterLoop:
            self = .settledPath
        case .immediate:
            self = .responsivePath
        }
    }

    var loopExitMode: MascotBehaviorLoopExitMode {
        delivery == .settled ? .afterLoop : .immediate
    }

    init?(metadata: [String: String]) {
        guard let rawDelivery = metadata["routing.delivery"],
              let delivery = MascotRoutingDelivery(rawValue: rawDelivery)
        else {
            return nil
        }
        let entry = metadata["routing.entry"].flatMap(MascotGraphEntryMode.init(rawValue:)) ?? .followPath
        self.init(delivery: delivery, entry: entry)
    }

    var metadata: [String: String] {
        [
            "routing.delivery": delivery.rawValue,
            "routing.entry": entry.rawValue
        ]
    }
}

struct MascotBehaviorPayload: Equatable, Codable {
    var motion: MascotBehaviorMotion?

    init(motion: MascotBehaviorMotion? = nil) {
        self.motion = motion
    }

    func withMotionClampedToRequestRange() -> MascotBehaviorPayload? {
        guard let motion else { return self }
        guard let clampedMotion = motion.clampedToRequestRange() else { return nil }
        return MascotBehaviorPayload(motion: clampedMotion)
    }
}

struct MascotBehaviorMotion: Equatable, Codable {
    static let minimumRequestSpeed = 0.2
    static let maximumRequestSpeed = 4.0

    var speed: Double?

    init(speed: Double? = nil) {
        self.speed = speed
    }

    func clampedToRequestRange() -> MascotBehaviorMotion? {
        guard let speed else { return self }
        guard speed.isFinite else { return nil }
        return MascotBehaviorMotion(
            speed: min(max(speed, Self.minimumRequestSpeed), Self.maximumRequestSpeed)
        )
    }
}

struct MascotRequestedBehaviorInput: Equatable {
    let source: String
    let family: MascotBehaviorFamily
    let priority: Double
    let mode: MascotInputMode
    let routingPolicy: MascotRoutingPolicy
    var loopExitMode: MascotBehaviorLoopExitMode { routingPolicy.loopExitMode }
    let inputLifetime: MascotInputLifetime
    let payload: MascotBehaviorPayload?
    let expiresAt: Date?

    init(
        source: String = "unknown",
        family: MascotBehaviorFamily,
        priority: Double,
        mode: MascotInputMode = .background,
        loopExitMode: MascotBehaviorLoopExitMode = .afterLoop,
        routingPolicy: MascotRoutingPolicy? = nil,
        inputLifetime: MascotInputLifetime = .held,
        payload: MascotBehaviorPayload? = nil,
        expiresAt: Date? = nil
    ) {
        self.source = source
        self.family = family
        self.priority = priority
        self.mode = mode
        self.routingPolicy = routingPolicy ?? MascotRoutingPolicy(loopExitMode: loopExitMode)
        self.inputLifetime = inputLifetime
        self.payload = payload
        self.expiresAt = expiresAt
    }
}

struct MascotResolvedBehaviorInputs {
    let activeRequestedInputs: [MascotRequestedBehaviorInput]
    let winner: MascotRequestedBehaviorInput?
    let suppressed: [MascotRequestedBehaviorInput]
    let inputs: [String: ConditionValue]
}

@MainActor
enum MascotBehaviorResolver {
    static func resolve(
        requestedInputs: [MascotRequestedBehaviorInput],
        now: Date = Date()
    ) -> MascotResolvedBehaviorInputs {
        let active = requestedInputs
            .filter { requestedInput in
                guard let expiresAt = requestedInput.expiresAt else { return true }
                return expiresAt > now
            }

        let winner = MascotRequestRanking.winner(in: active)
        let suppressed = active.filter { requestedInput in
            guard let winner else { return false }
            return requestedInput != winner
        }

        return MascotResolvedBehaviorInputs(
            activeRequestedInputs: active,
            winner: winner,
            suppressed: suppressed,
            inputs: inputs(winner: winner)
        )
    }

    private static func inputs(winner: MascotRequestedBehaviorInput?) -> [String: ConditionValue] {
        var inputs: [String: ConditionValue] = [
            MascotBehaviorFamily.rest.inputName: .bool(winner == nil),
            MascotCanvasInput.Behavior.hasActive: .bool(winner != nil),
            MascotCanvasInput.Behavior.exclusive: .bool(false),
            MascotCanvasInput.Behavior.priority: .number(0)
        ]
        for family in MascotBehaviorFamily.allCases where family != .rest {
            inputs[family.inputName] = .bool(winner?.family == family)
        }
        if let winner {
            inputs[MascotBehaviorFamily.rest.inputName] = .bool(winner.family == .rest)
            inputs[MascotCanvasInput.Behavior.exclusive] = .bool(winner.mode == .exclusive || winner.mode == .interrupt)
            inputs[MascotCanvasInput.Behavior.priority] = .number(winner.priority)
        }
        return inputs
    }
}

extension MascotBehaviorFamily {
    init?(behaviorInputName name: String) {
        self.init(rawValue: MascotCanvasInput.Behavior.rawName(from: name))
    }
}
