import Foundation
import MaskoPlayer

/// The calls the Mac makes on `MaskoPlayer`. A protocol so tests can drive
/// the arbiter line and the event routing with a fake player.
@MainActor
protocol MascotPlayerDriving: AnyObject {
    var onEvent: ((MaskoPlayer.Event) -> Void)? { get set }
    var sound: Bool { get set }
    /// `instant`: the start the value causes happens at once and goes
    /// straight to its target pose, skipping every transition.
    func set(_ name: String, _ value: Bool, instant: Bool)
    func set(_ name: String, _ value: Double, instant: Bool)
    func fire(_ name: String, instant: Bool)
    @discardableResult
    func updateDelivery(_ json: Data) -> Bool
    func destroy()
}

extension MaskoPlayer: MascotPlayerDriving {}

/// Turns the arbiter's resolved frames, and the Mac's own facts, into
/// `set` and `fire` calls on one player.
///
/// - A lasting value is `set`; a one-off (`.pulse`) is one `fire` when its
///   name turns on. The memory of a fire is the name, not the request id:
///   agent and Ko requests reuse one id for every turn.
/// - A fired name is never `set(name, false)`: on a canvas trigger input it
///   would cancel the fire.
/// - Values that turn on are sent before values that turn off, so each call
///   decides from a state that makes sense (no instant of rest between
///   working and needs you).
/// - `behavior::rest` and the Mac's frame metadata are never sent: the
///   player computes rest, and `hasActive`, `exclusive` and `priority` would
///   keep it false.
/// - Fires wait for the first frame on screen: before it, the player takes
///   values as start values, and a reaction's move would never play.
/// - A value that turns on in a `.reflex` frame (grab, held shake, tilt,
///   boop, celebrate, error, a cheer, a reminder reaction) goes with
///   `instant`: its pose starts at once, without a transition, as the old
///   engine's `.reflex` + `.startTargetLoop` requests did. So do the
///   person's slap and tilt, which the Mac sends as facts besides their boop
///   and fall. Every other call goes without it: the player starts the
///   person stopping (letting go, the pointer leaving) at once by itself.
/// - A pulse that leaves the frames before the first frame never fires: its
///   queued fire is dropped and its requests end at the first frame.
/// - A fire the player never answers is given up after `fireAnswerLimit`,
///   so its name can fire again (invariant I13).
///
/// Performance: a few dictionary operations per resolved frame; no timers
/// (a stale fire is found when its name turns on again).
@MainActor
final class MascotPlayerInputLine {
    static let notSent: Set<String> = [
        MascotBehaviorFamily.rest.inputName,
        MascotCanvasInput.Behavior.hasActive,
        MascotCanvasInput.Behavior.exclusive,
        MascotCanvasInput.Behavior.priority
    ]

    /// One value of a resolved frame, with the request that asked for it.
    struct Update {
        let name: String
        let value: ConditionValue
        let lifetime: MascotInputLifetime?
        let requestId: String?

        init(name: String, value: ConditionValue, lifetime: MascotInputLifetime? = nil, requestId: String? = nil) {
            self.name = name
            self.value = value
            self.lifetime = lifetime
            self.requestId = requestId
        }

        var isOff: Bool {
            if case .bool(false) = value { return true }
            return false
        }
    }

    /// Whether a frame's values that turn on go `instant`: only the old
    /// engine's `.reflex` routing.
    static func isInstant(_ policy: MascotRoutingPolicy?) -> Bool {
        policy?.delivery == .reflex
    }

    /// Every call made, for the debug panel and the timeline.
    enum Call: Equatable {
        case setBool(String, Bool, instant: Bool = false)
        case setNumber(String, Double)
        case fire(String, instant: Bool = false)
    }

    private enum OnState: Equatable {
        case held
        case fired
    }

    private weak var player: (any MascotPlayerDriving)?
    /// Names the delivery reads. Facts the Mac reports on its own (physics)
    /// reach the player only when the canvas reads them.
    let readNames: Set<String>
    let speedInputs: Set<String>
    var onCall: ((Call) -> Void)?

    /// How long a sent fire waits for `reactionDone` before the line gives
    /// it up. The arbiter stops holding the request after the same time.
    static let fireAnswerLimit: TimeInterval = MascotInputArbiter.reactionHoldLimit

    /// The clock, replaced in tests.
    var now: () -> Date = Date.init

    private var on: [String: OnState] = [:]
    /// Fires the player has not reported done, with the requests that asked
    /// for them. The arbiter keeps those requests until `reactionDone`.
    private var pendingFires: [String: Set<String>] = [:]
    /// When each pending fire reached the player (none while queued).
    private var fireSentAt: [String: Date] = [:]
    private var started = false
    /// `fromFrame`: a pulse of the arbiter's frames, as opposed to a click or
    /// a fact, so it is dropped when the frames turn it off before the start.
    private var queuedFires: [(name: String, instant: Bool, fromFrame: Bool)] = []
    private var queuedFacts: [String: ConditionValue] = [:]
    private var queuedFactOrder: [String] = []
    private var speedFactor: Double?

    init(player: any MascotPlayerDriving, readNames: Set<String>, speedInputs: Set<String>) {
        self.player = player
        self.readNames = readNames
        self.speedInputs = speedInputs
    }

    // MARK: - The arbiter

    /// - Parameter instant: the frame's routing is `.reflex`
    ///   (`isInstant`): every value that turns on goes with `instant`.
    func apply(_ updates: [Update], speed: Double? = nil, instant: Bool = false) {
        let sendable = updates.filter { !Self.notSent.contains($0.name) }
        for update in sendable where !update.isOff {
            turnOn(update, instant: instant)
        }
        for update in sendable where update.isOff {
            switch on.removeValue(forKey: update.name) {
            case .held:
                call(.setBool(update.name, false))
            case .fired, nil:
                // A fire is spent by the player; an unset name already reads
                // false.
                break
            }
        }
        applySpeed(speed)
    }

    private func turnOn(_ update: Update, instant: Bool) {
        switch update.value {
        case .number(let number):
            on[update.name] = .held
            call(.setNumber(update.name, number))
        case .bool:
            if update.lifetime == .pulse {
                switch on[update.name] {
                case nil:
                    on[update.name] = .fired
                    fire(update.name, requestId: update.requestId, instant: instant, fromFrame: true)
                case .fired:
                    // Still on: the same fire. A new request riding it is
                    // ended with it.
                    if let requestId = update.requestId, isAwaitingAnswer(update.name) {
                        pendingFires[update.name, default: []].insert(requestId)
                    }
                case .held:
                    break
                }
            } else if on[update.name] != .held {
                on[update.name] = .held
                call(.setBool(update.name, true, instant: instant))
            }
        }
    }

    /// Clip speed from the winner's `motion.speed` (an app's tempo). The
    /// player reads it from the canvas's speed inputs at the next clip.
    private func applySpeed(_ speed: Double?) {
        guard !speedInputs.isEmpty else { return }
        let factor = speed.map { min(4, max(0.2, $0)) } ?? 1
        guard factor != speedFactor else { return }
        speedFactor = factor
        for name in speedInputs.sorted() {
            call(.setNumber(name, factor))
        }
    }

    private func fire(_ name: String, requestId: String?, instant: Bool = false, fromFrame: Bool = false) {
        if !isAwaitingAnswer(name) {
            // A fire past its answer limit is given up: this one replaces it.
            pendingFires[name] = []
            if started {
                fireSentAt[name] = now()
                call(.fire(name, instant: instant))
            } else {
                fireSentAt[name] = nil
                queuedFires.append((name, instant, fromFrame))
            }
        }
        if let requestId {
            pendingFires[name]?.insert(requestId)
        }
    }

    /// The player spent a fire. Returns the requests to end in the arbiter.
    @discardableResult
    func reactionDone(_ name: String) -> Set<String> {
        fireSentAt[name] = nil
        return pendingFires.removeValue(forKey: name) ?? []
    }

    func isPending(requestId: String) -> Bool {
        pendingFires.contains { $0.value.contains(requestId) && isAwaitingAnswer($0.key) }
    }

    /// A fire of `name` is queued, or sent less than `fireAnswerLimit` ago
    /// and not answered yet.
    private func isAwaitingAnswer(_ name: String) -> Bool {
        guard pendingFires[name] != nil else { return false }
        guard let sentAt = fireSentAt[name] else { return true }
        return now().timeIntervalSince(sentAt) < Self.fireAnswerLimit
    }

    /// Every request still waiting on a fire, for a player that goes away.
    func abandonPendingFires() -> Set<String> {
        let ids = pendingFires.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        pendingFires = [:]
        fireSentAt = [:]
        queuedFires = []
        return ids
    }

    // MARK: - The person and the Mac's own facts

    /// A click on the mascot (rules.md 3.5): the Mac decides what a click is.
    func click() {
        guard readNames.contains(MascotPlayerInputNames.click) else { return }
        fire(MascotPlayerInputNames.click, requestId: nil)
    }

    /// A value that lasts (standing on the ground). Before the first
    /// frame only the latest value of each name is kept.
    func setFact(_ name: String, _ value: ConditionValue, always: Bool = false) {
        guard always || readNames.contains(name) else { return }
        guard started else {
            if queuedFacts.updateValue(value, forKey: name) == nil {
                queuedFactOrder.append(name)
            }
            return
        }
        sendFact(name, value)
    }

    /// Something that happens once (a wall hit): a fire, or it would
    /// be gone before the loop on screen ends.
    func fireFact(_ name: String) {
        guard readNames.contains(name) else { return }
        fire(name, requestId: nil)
    }

    private func sendFact(_ name: String, _ value: ConditionValue) {
        switch value {
        case .bool(let flag): call(.setBool(name, flag))
        case .number(let number): call(.setNumber(name, number))
        }
    }

    // MARK: - The first frame

    /// The first clip is on screen: values set from now on are no longer
    /// start values, so queued fires and facts go out. A pulse the frames
    /// turned off before now does not fire: returns its requests, to end in
    /// the arbiter.
    @discardableResult
    func firstFrameShown() -> Set<String> {
        guard !started else { return [] }
        started = true
        for name in queuedFactOrder {
            guard let value = queuedFacts[name] else { continue }
            sendFact(name, value)
        }
        queuedFacts = [:]
        queuedFactOrder = []
        let fires = queuedFires
        queuedFires = []
        var dropped = Set<String>()
        for queued in fires where pendingFires[queued.name] != nil {
            if queued.fromFrame, on[queued.name] != .fired {
                dropped.formUnion(pendingFires.removeValue(forKey: queued.name) ?? [])
                continue
            }
            fireSentAt[queued.name] = now()
            call(.fire(queued.name, instant: queued.instant))
        }
        return dropped
    }

    /// Sets a value before the start no matter whether a condition reads it
    /// (the Mac's built-in `physics::isGrounded`).
    func setStartValue(_ name: String, _ value: Bool) {
        call(.setBool(name, value))
    }

    private func call(_ call: Call) {
        guard let player else { return }
        switch call {
        case let .setBool(name, value, instant):
            player.set(name, value, instant: instant)
        case let .setNumber(name, value):
            player.set(name, value, instant: false)
        case let .fire(name, instant):
            player.fire(name, instant: instant)
        }
        onCall?(call)
    }
}
