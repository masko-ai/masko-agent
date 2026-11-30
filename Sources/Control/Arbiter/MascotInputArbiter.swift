import Foundation

/// Where a mascot request points, mirroring the graph's two input
/// namespaces one-to-one: `.behavior` targets a portable animation family
/// (`behavior::{family}`, every mascot resolves it to its own animation);
/// `.action` targets a mascot-specific named input (`action::{name}`).
/// Addressing is the only difference between the two cases — arbitration,
/// priority, TTL, dedupe, and lifetime are identical.
enum MascotInputTarget: Equatable {
    case behavior(MascotBehaviorFamily)
    case action(String)
}

enum MascotInputLifetime: String, Equatable, Codable {
    case pulse
    case held
}

struct MascotRequestedInput: Equatable {
    let id: String
    let source: String
    /// Registered app identity when the request came through AppRuntime.
    /// Internal producers keep using `source` without pretending to be apps.
    let appId: String?
    let target: MascotInputTarget
    let mode: MascotInputMode
    let routingPolicy: MascotRoutingPolicy
    var loopExitMode: MascotBehaviorLoopExitMode { routingPolicy.loopExitMode }
    let priority: Double
    let payload: MascotBehaviorPayload?
    let expiresAt: Date?
    let dedupeKey: String?
    let inputLifetime: MascotInputLifetime

    var family: MascotBehaviorFamily? {
        guard case let .behavior(family) = target else { return nil }
        return family
    }

    var actionName: String? {
        guard case let .action(name) = target else { return nil }
        return name
    }

    /// Fully qualified requested-stage input name. Both target namespaces use
    /// the exact graph-facing identifier carried through the rest of the input
    /// pipeline.
    var name: String {
        switch target {
        case let .behavior(family):
            return family.inputName
        case let .action(name):
            return MascotCanvasInput.Action.inputName(for: name)
        }
    }

    init(
        id: String = UUID().uuidString,
        source: String,
        appId: String? = nil,
        target: MascotInputTarget,
        mode: MascotInputMode = .background,
        loopExitMode: MascotBehaviorLoopExitMode = .afterLoop,
        routingPolicy: MascotRoutingPolicy? = nil,
        priority: Double,
        payload: MascotBehaviorPayload? = nil,
        expiresAt: Date? = nil,
        dedupeKey: String? = nil,
        inputLifetime: MascotInputLifetime = .held
    ) {
        self.id = id
        self.source = source
        self.appId = appId
        self.target = target
        self.mode = mode
        self.routingPolicy = routingPolicy ?? MascotRoutingPolicy(loopExitMode: loopExitMode)
        self.priority = priority
        self.payload = payload
        self.expiresAt = expiresAt
        self.dedupeKey = dedupeKey
        self.inputLifetime = inputLifetime
    }
}

extension MascotRequestedInput {
    var inputMetadata: [String: String] {
        // "type" keeps its historical values (behavior/action) for inspector
        // and analytics continuity; it mirrors the target case, nothing more.
        var metadata: [String: String] = [
            "id": id,
            "type": family != nil ? "behavior" : "action",
            "priority": String(priority),
            "mode": String(describing: mode),
            "loopExitMode": loopExitMode.rawValue
        ]
        metadata.merge(routingPolicy.metadata) { current, _ in current }
        if let family {
            metadata["family"] = family.rawValue
        }
        if let appId {
            metadata["appId"] = appId
        }
        if let expiresAt {
            metadata["expiresAt"] = ISO8601DateFormatter().string(from: expiresAt)
        }
        if let dedupeKey {
            metadata["dedupeKey"] = dedupeKey
        }
        metadata["inputLifetime"] = inputLifetime.rawValue
        if let speed = payload?.motion?.speed, speed.isFinite {
            metadata["motion.speed"] = String(speed)
        }
        return metadata
    }

    var timelineDetails: [String: MaskoTimelineValue] {
        var details: [String: MaskoTimelineValue] = [
            "input_source": .string(source),
            "mode": .string(mode.rawValue),
            "priority": .double(priority),
            "input_lifetime": .string(inputLifetime.rawValue),
            "has_ttl": .bool(expiresAt != nil),
            "has_dedupe_key": .bool(dedupeKey != nil)
        ]
        switch target {
        case .behavior(let family):
            details["target_kind"] = .string("behavior")
            details["target"] = .string(family.rawValue)
        case .action(let name):
            details["target_kind"] = .string("action")
            details["target"] = .string(name)
        }
        return details
    }
}

struct MascotResolvedInputFrame {
    let activeRequestedInputs: [MascotRequestedInput]
    let winner: MascotRequestedInput?
    /// Active requests that are not delivered with the winner. They do not
    /// reach the canvas.
    let suppressed: [MascotRequestedInput]
    let behaviorSnapshot: MascotResolvedBehaviorInputs

    /// Everything the winning app holds: the winner first, then every other
    /// active request from the same source, best ranked first. Ranking picks
    /// the app; the app's whole set reaches the canvas, so "working" stays on
    /// while "thinking" or "reading" come on next to it. A foreground winner
    /// (a permission prompt) is delivered alone, so another session's
    /// "reading" can never take the mascot away from "needs you".
    var deliveredRequests: [MascotRequestedInput] {
        Self.deliveredRequests(winner: winner, in: activeRequestedInputs)
    }

    static func deliveredRequests(
        winner: MascotRequestedInput?,
        in active: [MascotRequestedInput]
    ) -> [MascotRequestedInput] {
        guard let winner else { return [] }
        guard winner.mode == .background else { return [winner] }
        let others = active
            .filter { $0.source == winner.source && $0.id != winner.id }
            .sorted { lhs, rhs in
                if MascotRequestRanking.rankedBefore(rhs, lhs) { return true }
                if MascotRequestRanking.rankedBefore(lhs, rhs) { return false }
                return lhs.id < rhs.id
            }
        return [winner] + others
    }

    /// The one behavior a delivered group shows: its first request when that
    /// is a behavior (the winner), else the group's best-ranked behavior.
    static func groupBehavior(
        in group: [MascotRequestedInput]
    ) -> MascotRequestedBehaviorInput? {
        if let behavior = group.first?.requestedBehaviorInput {
            return behavior
        }
        return MascotRequestRanking.winner(in: group.compactMap(\.requestedBehaviorInput))
    }
}

private struct MascotTimelineRequestSnapshot: Equatable {
    let id: String
    let source: String
    let appId: String?
    let target: MascotInputTarget
    let mode: MascotInputMode
    let routingPolicy: MascotRoutingPolicy
    let priority: Double
    let payload: MascotBehaviorPayload?
    let inputLifetime: MascotInputLifetime

    init(_ request: MascotRequestedInput) {
        id = request.id
        source = request.source
        appId = request.appId
        target = request.target
        mode = request.mode
        routingPolicy = request.routingPolicy
        priority = request.priority
        payload = request.payload
        inputLifetime = request.inputLifetime
    }
}

private struct MascotTimelineVerdictSnapshot: Equatable {
    let winner: MascotTimelineRequestSnapshot?
    let suppressed: [MascotTimelineRequestSnapshot]

    init(_ frame: MascotResolvedInputFrame) {
        winner = frame.winner.map(MascotTimelineRequestSnapshot.init)
        suppressed = frame.suppressed
            .map(MascotTimelineRequestSnapshot.init)
            .sorted { $0.id < $1.id }
    }
}

@MainActor
struct MascotInputTransaction {
    private(set) var requestedInputs: [MascotRequestedInput] = []
    private(set) var clearIds: [String] = []
    private(set) var clearSourceDedupeKeys: [(source: String, dedupeKey: String)] = []
    private let source: String?

    init(source: String? = nil) {
        self.source = source
    }

    mutating func submit(_ request: MascotRequestedInput) {
        guard let source else {
            requestedInputs.append(request)
            return
        }
        requestedInputs.append(MascotRequestedInput(
            id: request.id,
            source: source,
            appId: source,
            target: request.target,
            mode: request.mode,
            routingPolicy: request.routingPolicy,
            priority: request.priority,
            payload: request.payload,
            expiresAt: request.expiresAt,
            dedupeKey: request.dedupeKey,
            inputLifetime: request.inputLifetime
        ))
    }

    mutating func clear(_ inputId: String) {
        clearIds.append(inputId)
    }

    mutating func clearBehavior(key: String, scope: MascotBehaviorScope = .app) {
        guard let source else {
            assertionFailure("MascotInputTransaction.clearBehavior requires an app source")
            return
        }
        clearSourceDedupeKeys.append((source, scope.dedupeKey(for: key)))
    }

    @discardableResult
    mutating func behavior(
        _ family: MascotBehaviorFamily,
        priority: Double,
        mode: MascotInputMode,
        routingPolicy: MascotRoutingPolicy = .settledPath,
        lifetime: MascotInputLifetime = .held,
        payload: MascotBehaviorPayload? = nil,
        ttl: TimeInterval? = nil,
        key: String? = nil,
        scope: MascotBehaviorScope = .app
    ) -> String {
        guard let source else {
            assertionFailure("MascotInputTransaction.behavior requires an app source")
            return UUID().uuidString
        }

        let id = UUID().uuidString
        requestedInputs.append(MascotRequestedInput(
            id: id,
            source: source,
            appId: source,
            target: .behavior(family),
            mode: mode,
            routingPolicy: routingPolicy,
            priority: priority,
            payload: payload?.withMotionClampedToRequestRange(),
            expiresAt: ttl.map { Date().addingTimeInterval($0) },
            dedupeKey: key.map { scope.dedupeKey(for: $0) },
            inputLifetime: lifetime
        ))
        return id
    }

    /// The `action::{name}` twin of ``behavior(_:priority:mode:routingPolicy:lifetime:payload:ttl:key:scope:)``.
    /// Clear it with ``clearBehavior(key:scope:)``: keys are shared.
    @discardableResult
    mutating func action(
        _ name: String,
        priority: Double,
        mode: MascotInputMode,
        routingPolicy: MascotRoutingPolicy = .settledPath,
        lifetime: MascotInputLifetime = .held,
        ttl: TimeInterval? = nil,
        key: String? = nil,
        scope: MascotBehaviorScope = .app,
        payload: MascotBehaviorPayload? = nil
    ) -> String {
        guard let source else {
            assertionFailure("MascotInputTransaction.action requires an app source")
            return UUID().uuidString
        }

        let id = UUID().uuidString
        requestedInputs.append(MascotRequestedInput(
            id: id,
            source: source,
            appId: source,
            target: .action(name),
            mode: mode,
            routingPolicy: routingPolicy,
            priority: priority,
            payload: payload?.withMotionClampedToRequestRange(),
            expiresAt: ttl.map { Date().addingTimeInterval($0) },
            dedupeKey: key.map { scope.dedupeKey(for: $0) },
            inputLifetime: lifetime
        ))
        return id
    }
}

@MainActor
extension MascotResolvedInputFrame {
    var evaluationInputName: String? {
        guard let winner else { return nil }
        switch winner.target {
        case .behavior:
            return winner.requestedBehaviorInput?.family.inputName
        case let .action(name):
            return MascotCanvasInput.Action.inputName(for: name)
        }
    }

    func delivering(
        winner: MascotRequestedInput?,
        behaviorSnapshot: MascotResolvedBehaviorInputs
    ) -> MascotResolvedInputFrame {
        MascotResolvedInputFrame(
            activeRequestedInputs: activeRequestedInputs,
            winner: winner,
            suppressed: suppressed,
            behaviorSnapshot: behaviorSnapshot
        )
    }
}

@MainActor
final class MascotInputArbiter {
    typealias ExpiryScheduler = @MainActor (
        _ id: String,
        _ interval: TimeInterval,
        _ fire: @escaping @MainActor () -> Void
    ) -> Task<Void, Never>

    private var requestedInputsById: [String: MascotRequestedInput] = [:]
    private var expiryTasksById: [String: Task<Void, Never>] = [:]
    private let resolvedInputPublisher: any MascotResolvedInputSink
    private let expiryScheduler: ExpiryScheduler
    private var lastTimelineVerdict: MascotTimelineVerdictSnapshot?
    private(set) var resolvedWinner: MascotRequestedInput?

    /// Whether the mascot still has to play the reaction a one-off request
    /// asked for. The player plays a reaction the person did not cause when
    /// the loop on screen ends, which can be after the request's time, so a
    /// one-off stays until its reaction is done (`reactionFinished`) instead
    /// of leaving the frame early and letting another pose win at the loop
    /// end. The old engine never says so.
    var isReactionPending: (_ requestId: String) -> Bool = { _ in false }

    /// How long a one-off can outlive its time while its reaction waits,
    /// so a reaction that never reports back cannot hold the mascot.
    static let reactionHoldLimit: TimeInterval = 30

    init(
        resolvedInputSink: any MascotResolvedInputSink,
        expiryScheduler: @escaping ExpiryScheduler = MascotInputArbiter.defaultExpiryScheduler
    ) {
        self.resolvedInputPublisher = resolvedInputSink
        self.expiryScheduler = expiryScheduler
    }

    var activeRequestedInputs: [MascotRequestedInput] {
        Array(requestedInputsById.values)
    }

    func upsert(_ requestedInput: MascotRequestedInput, now: Date = Date()) {
        recordRequestAccepted(requestedInput)
        store(requestedInput, now: now)
        expire(now: now)
        publishResolved(now: now)
    }

    func apply(_ transaction: MascotInputTransaction, now: Date = Date()) {
        var changed = false

        for id in transaction.clearIds {
            if requestedInputsById.removeValue(forKey: id) != nil {
                cancelExpiry(id: id)
                changed = true
            }
        }

        for clear in transaction.clearSourceDedupeKeys {
            let removed = remove { $0.source == clear.source && $0.dedupeKey == clear.dedupeKey }
            changed = changed || removed
        }

        for requestedInput in transaction.requestedInputs {
            recordRequestAccepted(requestedInput)
            store(requestedInput, now: now)
            changed = true
        }

        guard changed else { return }
        expire(now: now)
        publishResolved(now: now)
    }

    func clear(id: String, now: Date = Date()) {
        guard requestedInputsById.removeValue(forKey: id) != nil else { return }
        cancelExpiry(id: id)
        expire(now: now)
        publishResolved(now: now)
    }

    func clear(source: String, dedupeKey: String, now: Date = Date()) {
        guard remove(where: { $0.source == source && $0.dedupeKey == dedupeKey }) else { return }
        expire(now: now)
        publishResolved(now: now)
    }

    func clear(source: String, now: Date = Date()) {
        guard remove(where: { $0.source == source }) else { return }
        expire(now: now)
        publishResolved(now: now)
    }

    /// Actions name inputs of one mascot's graph, so a new mascot drops them.
    /// It always republishes, even with no action to drop, so portable
    /// behaviors are re-projected against the new graph.
    func runtimeMascotDidCommit(now: Date = Date()) {
        remove { $0.actionName != nil }
        expire(now: now)
        publishResolved(now: now)
    }

    func reset(now: Date = Date()) {
        guard !requestedInputsById.isEmpty || !expiryTasksById.isEmpty else { return }
        for task in expiryTasksById.values { task.cancel() }
        expiryTasksById.removeAll()
        requestedInputsById.removeAll()
        publishResolved(now: now)
    }

    func expire(now: Date = Date()) {
        remove { hasExpired($0, now: now) }
    }

    /// Drops every matching request and its pending expiry; true when any went.
    @discardableResult
    private func remove(where shouldRemove: (MascotRequestedInput) -> Bool) -> Bool {
        let removedIds = requestedInputsById.values.filter(shouldRemove).map(\.id)
        for id in removedIds {
            requestedInputsById.removeValue(forKey: id)
            cancelExpiry(id: id)
        }
        return !removedIds.isEmpty
    }

    /// The mascot played, or dropped, the reaction these one-off requests
    /// asked for: they end now, even before their time.
    func reactionFinished(requestIds: Set<String>, now: Date = Date()) {
        var changed = false
        for id in requestIds {
            guard let request = requestedInputsById[id], request.inputLifetime == .pulse else { continue }
            requestedInputsById.removeValue(forKey: id)
            cancelExpiry(id: id)
            changed = true
        }
        guard changed else { return }
        expire(now: now)
        publishResolved(now: now)
    }

    private func hasExpired(_ request: MascotRequestedInput, now: Date) -> Bool {
        guard let expiresAt = request.expiresAt, expiresAt <= now else { return false }
        return !isHeldForReaction(request, now: now)
    }

    private func isHeldForReaction(_ request: MascotRequestedInput, now: Date) -> Bool {
        guard request.inputLifetime == .pulse, let expiresAt = request.expiresAt else { return false }
        return now < expiresAt.addingTimeInterval(Self.reactionHoldLimit)
            && isReactionPending(request.id)
    }

    func publishResolved(now: Date = Date()) {
        let decision = resolveRequestedInputs(now: now)
        resolvedWinner = decision.winner
        recordVerdictChange(decision)
        resolvedInputPublisher.publishResolvedInputs(decision)
    }

    /// The verdict goes to the local developer timeline only; production
    /// analytics keep the five-minute `desktop_mascot_requested` rollup.
    private func recordVerdictChange(_ decision: MascotResolvedInputFrame) {
        let snapshot = MascotTimelineVerdictSnapshot(decision)
        guard lastTimelineVerdict != snapshot else { return }
        let previousWinnerID = lastTimelineVerdict?.winner?.id
        lastTimelineVerdict = snapshot

        let suppressedIds = decision.suppressed.map(\.id).sorted()
        var details: [String: MaskoTimelineValue] = [
            "active_request_ids": .strings(decision.activeRequestedInputs.map(\.id).sorted()),
            "suppressed_request_ids": .strings(suppressedIds),
            "suppressed_sources": .strings(Array(Set(decision.suppressed.map(\.source))).sorted()),
            "suppressed_requests": .array(
                snapshot.suppressed.map(Self.timelineValue)
            )
        ]
        if let winner = decision.winner {
            details["winner_source"] = .string(winner.source)
            details["winner_priority"] = .double(winner.priority)
            details["winner_mode"] = .string(winner.mode.rawValue)
            switch winner.target {
            case .behavior(let family):
                details["winner_target_kind"] = .string("behavior")
                details["winner_target"] = .string(family.rawValue)
            case .action(let name):
                details["winner_target_kind"] = .string("action")
                details["winner_target"] = .string(name)
            }
        }
        MaskoDeveloperTimeline.shared.emit(
            .mascotArbitrationVerdictChanged,
            source: "mascot-input-arbiter",
            level: .detail,
            appId: decision.winner?.appId,
            requestId: decision.winner?.id,
            from: previousWinnerID,
            to: decision.winner?.id,
            details: details
        )
    }

    private static func timelineValue(
        _ request: MascotTimelineRequestSnapshot
    ) -> MaskoTimelineValue {
        var fields: [String: MaskoTimelineValue] = [
            "request_id": .string(request.id),
            "source": .string(request.source),
            "mode": .string(request.mode.rawValue),
            "priority": .double(request.priority),
            "input_lifetime": .string(request.inputLifetime.rawValue),
            "routing_delivery": .string(request.routingPolicy.delivery.rawValue),
            "routing_entry": .string(request.routingPolicy.entry.rawValue)
        ]
        if let appId = request.appId {
            fields["app_id"] = .string(appId)
        }
        if let speed = request.payload?.motion?.speed {
            fields["motion_speed"] = .double(speed)
        }
        switch request.target {
        case .behavior(let family):
            fields["target_kind"] = .string("behavior")
            fields["target"] = .string(family.rawValue)
        case .action(let name):
            fields["target_kind"] = .string("action")
            fields["target"] = .string(name)
        }
        return .object(fields)
    }

    private func recordRequestAccepted(_ request: MascotRequestedInput) {
        MaskoDeveloperTimeline.shared.emit(
            .mascotRequestAccepted,
            source: "mascot-input-arbiter",
            level: .detail,
            outcome: .success,
            appId: request.appId,
            requestId: request.id,
            details: request.timelineDetails
        )
    }

    private func store(_ request: MascotRequestedInput, now: Date) {
        // Demand side: capture who asked for what here, where the original
        // requester + target are still intact. The resolved/canvas stages
        // overwrite `source` with "mascot-arbiter" and drop the target.
        // Family and named targets share one request mechanism; the two
        // analytics counters only preserve the event's historical payload keys.
        switch request.target {
        case let .behavior(family):
            AnalyticsService.shared.recordBehaviorRequested(
                source: request.source,
                family: family.rawValue
            )
        case let .action(name):
            AnalyticsService.shared.recordActionRequested(
                source: request.source,
                action: name
            )
        }

        if let dedupeKey = request.dedupeKey {
            remove { $0.source == request.source && $0.dedupeKey == dedupeKey }
        }
        requestedInputsById[request.id] = request
        scheduleExpiry(for: request, now: now)
        assert(
            Set(expiryTasksById.keys).isSubset(of: requestedInputsById.keys),
            "every expiry timer belongs to a stored request (invariant I11)"
        )
    }

    /// The requests with a pending expiry timer, for invariant checks.
    var pendingExpiryIds: Set<String> {
        Set(expiryTasksById.keys)
    }

    private func resolveRequestedInputs(now: Date) -> MascotResolvedInputFrame {
        // Ranking keeps the first of equal requests, so they go in id order:
        // the dictionary's order changes with arrival and would let a tie
        // flip the winner.
        let active = requestedInputsById.values
            .filter { request in
                !hasExpired(request, now: now)
            }
            .sorted { $0.id < $1.id }

        // Ranking picks the winning app; its active requests are delivered
        // with it unless the winner is a foreground request. Everything else
        // stays suppressed.
        let winner = MascotRequestRanking.winner(in: active)
        let delivered = MascotResolvedInputFrame.deliveredRequests(winner: winner, in: active)
        let deliveredIds = Set(delivered.map(\.id))
        let suppressed = active.filter { !deliveredIds.contains($0.id) }

        return MascotResolvedInputFrame(
            activeRequestedInputs: active,
            winner: winner,
            suppressed: suppressed,
            behaviorSnapshot: behaviorSnapshot(for: delivered, now: now)
        )
    }

    private func behaviorSnapshot(
        for group: [MascotRequestedInput],
        now: Date
    ) -> MascotResolvedBehaviorInputs {
        guard let behavior = MascotResolvedInputFrame.groupBehavior(in: group) else {
            return MascotBehaviorResolver.resolve(requestedInputs: [], now: now)
        }
        return MascotBehaviorResolver.resolve(requestedInputs: [behavior], now: now)
    }

    private func scheduleExpiry(for requestedInput: MascotRequestedInput, now: Date) {
        cancelExpiry(id: requestedInput.id)
        guard let expiresAt = requestedInput.expiresAt else { return }
        let interval = expiresAt.timeIntervalSince(now)
        guard interval > 0 else {
            // Already past its time and kept for its reaction: it still needs
            // the timer that ends the hold, or it stays until some unrelated
            // change (invariant I11).
            if isHeldForReaction(requestedInput, now: now) {
                let holdEnd = expiresAt.addingTimeInterval(Self.reactionHoldLimit)
                expiryTasksById[requestedInput.id] = expiryScheduler(
                    requestedInput.id,
                    holdEnd.timeIntervalSince(now)
                ) { [weak self] in
                    self?.clear(id: requestedInput.id, now: holdEnd)
                }
            }
            return
        }
        expiryTasksById[requestedInput.id] = expiryScheduler(requestedInput.id, interval) { [weak self] in
            guard let self else { return }
            if let current = self.requestedInputsById[requestedInput.id],
               self.isHeldForReaction(current, now: expiresAt) {
                // Its reaction still waits for the loop end: keep it until
                // `reactionFinished`, at most the hold limit.
                self.expiryTasksById[requestedInput.id] = self.expiryScheduler(
                    requestedInput.id,
                    Self.reactionHoldLimit
                ) { [weak self] in
                    self?.clear(id: requestedInput.id, now: expiresAt.addingTimeInterval(Self.reactionHoldLimit))
                }
                return
            }
            self.clear(id: requestedInput.id, now: expiresAt)
        }
    }

    private func cancelExpiry(id: String) {
        expiryTasksById[id]?.cancel()
        expiryTasksById[id] = nil
    }

    static func defaultExpiryScheduler(
        id: String,
        interval: TimeInterval,
        fire: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        // One sleeping task per TTL request; no loop or polling. The task
        // cancels on replacement, clear, source clear, or runtime stop.
        Task { @MainActor in
            let nanoseconds = UInt64(interval * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            fire()
        }
    }
}

extension MascotRequestedInput {
    var requestedBehaviorInput: MascotRequestedBehaviorInput? {
        guard case let .behavior(resolvedFamily) = target else { return nil }
        return MascotRequestedBehaviorInput(
            source: source,
            family: resolvedFamily,
            priority: priority,
            mode: mode,
            loopExitMode: loopExitMode,
            routingPolicy: routingPolicy,
            inputLifetime: inputLifetime,
            payload: payload,
            expiresAt: expiresAt
        )
    }
}
