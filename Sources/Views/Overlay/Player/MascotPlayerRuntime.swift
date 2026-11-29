import AppKit
import Foundation
import MaskoPlayer

/// What the player's events move: the window's slide and the visible body.
/// `PhysicsEngine` in the app, a recorder in tests.
@MainActor
protocol MascotPlayerPhysics: AnyObject {
    func setEdgeMovement(_ movement: EdgeMovement?, duration: Double, isLoop: Bool)
    func invalidateMaskInsets()
    func updateMaskInsets(_ normalized: NormalizedMaskInsets)
}

extension PhysicsEngine: MascotPlayerPhysics {}

/// One release ready for the player: the Mac's copy of its delivery with
/// the old names renamed, its media, and the delivery the player gets, every
/// link pointed at the local cache.
struct MascotPreparedDelivery {
    /// The saved config this release plays, upgraded: names, movement,
    /// physics and masks read it.
    let config: MaskoAnimationConfig
    /// The delivery with Masko's links, renamed.
    let document: MascotDeliveryDocument
    /// What the player gets: the same delivery with `file:` links.
    let localized: Data
    let source: MascotDeliverySource?
    /// The installed mascot, the same for every release of it.
    let mascotKey: String
    let media: [MascotMediaFile]
    /// Files still missing after the download before the start.
    var missing: [MascotMediaFile]
    /// The clip timings written into `localized`, by edge. Fixed for the
    /// player's life: its link refreshes must give the same graph.
    var timings: [String: MascotClipTiming] = [:]

    var releaseId: String? { document.releaseId }
    var isWrapped: Bool { document.isWrapped }

    /// Whether this is the same release as `other`, so a running player can
    /// keep playing it.
    func isSameRelease(as other: MascotPreparedDelivery) -> Bool {
        mascotKey == other.mascotKey
            && isWrapped == other.isWrapped
            && document.shape != nil
            && document.shape == other.document.shape
    }
}

/// The desk mascot played by `MaskoPlayer`. The player decides which clip
/// plays and shows it; this runtime is the Mac around it:
///
/// - the arbiter's frames and the Mac's facts become `set` and `fire`
///   (`MascotPlayerInputLine`);
/// - `.pose`, `.clip` and `.movement` drive the window's movement, the
///   clickable body, the feet on the ground, analytics, logs, the debug
///   panel and the playback facts on the bus;
/// - `.reactionDone` ends the arbiter request that asked for it;
/// - a delivery the player refuses before its first frame goes back to the
///   launcher, which records the refusal and closes the starting card.
///
/// Performance: one main-actor callback per player event (a pose, a clip
/// start or loop, a move) and a mask lookup per new clip, cached by
/// `MaskInsetsProvider`. No timers of its own besides a background media
/// retry while files are missing.
@MainActor
@Observable
final class MascotPlayerRuntime: MascotDebugHUDSource {
    enum StartOutcome: Equatable {
        case shown
        case refused(code: String, detail: String?)
    }

    /// Codes a player gives when it refuses a delivery (rules.md 1.2, 1.3),
    /// plus the engine failing to run.
    static let refusalCodes: Set<String> = [
        "unreadable", "unsupported_delivery", "unsupported_contract", "missing_feature",
        "unsupported_graph", "invalid_graph", "unknown_operator", "unknown_condition_key",
        "engine_failed", "engine_unavailable"
    ]

    // MARK: - Debug panel

    private(set) var debugTitle = "starting (player)"
    private(set) var debugLastInput: String?
    private(set) var debugLastInputTime: Date?
    private(set) var debugLastResult: String?
    private(set) var debugLines: [String] = []
    var debugMaskInsets: (top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat) = (0, 0, 0, 0)

    // MARK: - Wiring

    @ObservationIgnored private(set) var prepared: MascotPreparedDelivery
    @ObservationIgnored private let cache: VideoCache
    @ObservationIgnored let player: any MascotPlayerDriving
    @ObservationIgnored private let line: MascotPlayerInputLine
    @ObservationIgnored private weak var presenter: (any MascotPlayerPresenting)?
    @ObservationIgnored private let bus: (any MascotInputBus)?
    @ObservationIgnored weak var physics: (any MascotPlayerPhysics)?
    @ObservationIgnored var onStartOutcome: ((StartOutcome) -> Void)?
    /// The arbiter requests whose reaction the player finished.
    @ObservationIgnored var onReactionFinished: ((Set<String>) -> Void)?
    /// A link refresh found another release of this mascot.
    @ObservationIgnored var onNewRelease: (() -> Void)?
    @ObservationIgnored var onMaskInsetsChanged: (MascotPanelHitTestRegion?) -> Void = { _ in }
    @ObservationIgnored var currentMascotSize: () -> CGFloat = { 180 }
    @ObservationIgnored var mediaRetryDelays: [UInt64] = [2, 4, 8, 16, 30].map { $0 * 1_000_000_000 }

    // MARK: - What is on screen

    @ObservationIgnored private(set) var isFirstFrameShown = false
    /// The player refused the release before its first frame.
    @ObservationIgnored private(set) var isFailedStart = false
    @ObservationIgnored private var isTornDown = false
    @ObservationIgnored private(set) var currentPose: String?
    @ObservationIgnored private(set) var onScreenClip: String?
    @ObservationIgnored private var onScreenLoop: String?
    @ObservationIgnored private var currentMove: String?
    @ObservationIgnored private var lastOrigin: MascotInputOrigin?
    @ObservationIgnored private var mediaTask: Task<Void, Never>?
    /// The menu bar's Mute, applied to the live player.
    @ObservationIgnored private var soundObserver: NSObjectProtocol?
    @ObservationIgnored private let edgesById: [String: MaskoAnimationEdge]
    @ObservationIgnored private let nodeNames: [String: String]

    init(
        prepared: MascotPreparedDelivery,
        presenter: (any MascotPlayerPresenting)?,
        bus: (any MascotInputBus)?,
        cache: VideoCache = .shared,
        makePlayer: @MainActor (Data, (@MainActor () async throws -> Data)?) -> any MascotPlayerDriving
    ) {
        self.cache = cache
        self.prepared = prepared
        self.presenter = presenter
        self.bus = bus
        edgesById = Dictionary(prepared.config.edges.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        nodeNames = Dictionary(prepared.config.nodes.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })

        // The player reads links from every delivery it gets; a refresh
        // returns the same local files with a longer lease.
        var refresh: (@MainActor () async throws -> Data)?
        weak var weakSelf: MascotPlayerRuntime?
        if prepared.source != nil {
            refresh = {
                guard let runtime = weakSelf else { throw CancellationError() }
                return try await runtime.freshLocalizedDelivery()
            }
        }
        let player = makePlayer(prepared.localized, refresh)
        self.player = player
        line = MascotPlayerInputLine(
            player: player,
            readNames: prepared.document.readInputNames,
            speedInputs: prepared.document.speedInputNames
        )
        weakSelf = self

        // Set at once: a refused delivery reports on the player's first turn.
        player.onEvent = { [weak self] event in
            self?.handle(event)
        }
        // Clip voices on the desk (design decision 5) unless the menu bar's
        // Mute is on. The player plays its edge sounds either way: muting
        // them needs a player API.
        player.sound = !SoundPreference.shared.isMuted
        soundObserver = NotificationCenter.default.addObserver(
            forName: SoundPreference.didChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.player.sound = !SoundPreference.shared.isMuted
            }
        }
        // Today's built-in start value: the mascot stands on the ground.
        line.setStartValue(MascotPlayerInputNames.isGrounded, true)
        line.onCall = { [weak self] call in
            self?.record(call)
        }
        presenter?.present(player, accessibilityName: prepared.config.name)
        log("player_created", details: [
            "mascot": .string(prepared.config.name),
            "release_id": .string(prepared.releaseId ?? "none"),
            "wrapped": .bool(prepared.isWrapped),
            "media_files": .int(prepared.media.count),
            "missing_files": .int(prepared.missing.count)
        ])
        print(
            "[masko-agent] player: starting \(prepared.config.name)"
                + " release=\(prepared.releaseId ?? "none") wrapped=\(prepared.isWrapped)"
                + " files=\(prepared.media.count) missing=\(prepared.missing.count)"
        )
    }

    // MARK: - The arbiter line

    func setResolvedInput(
        name: String,
        value: ConditionValue,
        loopExitMode: MascotBehaviorLoopExitMode,
        routingPolicy: MascotRoutingPolicy?,
        payload: MascotBehaviorPayload?,
        options: MascotOverlayInputOptions
    ) {
        setResolvedInputs(
            [MascotOverlayInputUpdate(name: name, value: value, lifetime: options.inputLifetime)],
            evaluationInputName: name,
            loopExitMode: loopExitMode,
            routingPolicy: routingPolicy,
            payload: payload,
            options: options
        )
    }

    func setResolvedInputs(
        _ updates: [MascotOverlayInputUpdate],
        evaluationInputName: String,
        loopExitMode: MascotBehaviorLoopExitMode,
        routingPolicy: MascotRoutingPolicy?,
        payload: MascotBehaviorPayload?,
        options: MascotOverlayInputOptions
    ) {
        guard !isTornDown else { return }
        if let origin = options.origin {
            lastOrigin = origin
        }
        let lineUpdates = updates.map { update in
            MascotPlayerInputLine.Update(
                name: update.name,
                value: update.value,
                lifetime: update.lifetime ?? (update.name == evaluationInputName ? options.inputLifetime : nil),
                requestId: update.requestId
                    ?? (update.name == evaluationInputName ? options.origin?.requestId : nil)
            )
        }
        line.apply(
            lineUpdates,
            speed: payload?.motion?.speed,
            instant: MascotPlayerInputLine.isInstant(routingPolicy)
        )
    }

    func setAgentEventTrigger(_ name: String) {
        guard !isTornDown else { return }
        line.fireFact(MascotRawInput.Namespace.agentPrefix + name)
    }

    func handleClick() {
        guard !isTornDown else { return }
        line.click()
    }

    func isReactionPending(requestId: String) -> Bool {
        line.isPending(requestId: requestId)
    }

    // MARK: - Physics and motion facts

    /// A lasting fact (tilt, standing on the ground), for the names the
    /// canvas reads.
    func setFact(_ name: String, _ value: ConditionValue) {
        guard !isTornDown else { return }
        line.setFact(name, value)
    }

    /// A one-time fact (a wall hit, a slap), as a fire.
    func fireFact(_ name: String) {
        guard !isTornDown else { return }
        line.fireFact(name)
    }

    /// Physics reports `isGrounded:true|false` and hits by bare name.
    func physicsCollision(_ report: String) {
        if report.hasPrefix("isGrounded:") {
            setFact(MascotPlayerInputNames.isGrounded, .bool(report.hasSuffix("true")))
        } else {
            fireFact("physics::\(report)")
        }
    }

    // MARK: - Events

    func handle(_ event: MaskoPlayer.Event) {
        guard !isTornDown else { return }
        switch event {
        case .pose(let pose):
            poseEntered(pose)
        case .clip(let clip, let kind, let rate):
            clipShown(clip, kind: kind, rate: rate)
        case .movement(let edge, _, _, let seconds):
            physics?.setEdgeMovement(edgesById[edge]?.effectiveMovement, duration: seconds, isLoop: false)
        case .reactionDone(let name, let used):
            reactionDone(name, used: used)
        case .error(let code, let detail):
            failed(code, detail: detail)
        }
    }

    private func poseEntered(_ pose: String) {
        if let move = currentMove, let edge = edgesById[move] {
            MascotPlaybackEvents.publishEdgeEnded(
                edge: edge, timedOut: false, config: prepared.config, bus: bus
            )
        }
        currentMove = nil
        onScreenLoop = nil
        // The move ended or was cut: its slide stops here.
        physics?.setEdgeMovement(nil, duration: 0, isLoop: false)
        currentPose = pose
        let name = nodeName(pose)
        let hasLoop = prepared.config.edges.contains { $0.isLoop && $0.source == pose && $0.videos.hevc != nil }
        debugTitle = "\(name) (player)"
        debugLines = outgoingMoves(from: pose)
        MascotPlaybackEvents.publishNodeEntered(nodeId: pose, nodeName: name, isLooping: hasLoop, bus: bus)
        print("[masko-agent] player: arrived at \(name)")
        log("pose_entered", details: ["node_id": .string(pose), "node": .string(name)])
    }

    /// The clip on screen, when it started and at what rate, for the motion
    /// debug view. `.clip` repeats on every loop, so a loop restarts it.
    struct ClipClock: Equatable {
        let edgeId: String
        let since: Date
        let rate: Double
        let motionUrl: String?
        let duration: Double

        /// Seconds into the clip, as made.
        var time: Double {
            let t = Date().timeIntervalSince(since) * rate
            return duration > 0 ? min(t, duration) : t
        }
    }

    @ObservationIgnored private(set) var clipClock: ClipClock?

    private func clipShown(_ clip: String, kind: MaskoPlayer.ClipKind, rate: Double) {
        if case .still = kind {
            clipClock = nil
        } else if let edge = edgesById[clip] {
            clipClock = ClipClock(edgeId: clip, since: Date(), rate: max(rate, 0.01), motionUrl: edge.motionUrl, duration: edge.duration)
        } else {
            clipClock = nil
        }
        if !isFirstFrameShown {
            isFirstFrameShown = true
            line.firstFrameShown()
            presenter?.promote(player)
            onStartOutcome?(.shown)
            onStartOutcome = nil
            startMediaUpkeep()
        }
        let isNewClip = clip != onScreenClip
        onScreenClip = clip
        switch kind {
        case .pose:
            guard let edge = edgesById[clip] else { return }
            if isNewClip {
                // `.clip` repeats on every loop; a pose clip counts once.
                let node = edge.target
                AnalyticsService.shared.recordAnimationPlayed(id: node, label: nodeName(node), isLoop: true)
                publishEdgeStarted(edge, isLooping: true)
                updateMask(for: edge)
                log("loop_shown", edge: edge, rate: rate)
            }
            if clip != onScreenLoop {
                onScreenLoop = clip
                // A walking loop carries the window on every loop.
                physics?.setEdgeMovement(edge.movement(playingAt: rate), duration: edge.duration / max(rate, 0.01), isLoop: true)
            }
        case .move:
            guard let edge = edgesById[clip] else { return }
            currentMove = clip
            onScreenLoop = nil
            if edge.effectiveMovement == nil {
                physics?.setEdgeMovement(nil, duration: 0, isLoop: false)
            } else if edge.movement == nil {
                // The player announces only movements the canvas wrote; a
                // walk read from the clip's travel starts here.
                physics?.setEdgeMovement(edge.movement(playingAt: rate), duration: edge.duration / max(rate, 0.01), isLoop: false)
            }
            let label = "\(nodeName(edge.source)) -> \(nodeName(edge.target))"
            AnalyticsService.shared.recordAnimationPlayed(id: edge.id, label: label, isLoop: false)
            publishEdgeStarted(edge, isLooping: false)
            updateMask(for: edge)
            print("[masko-agent] player: transition: \(nodeName(edge.source)) → \(nodeName(edge.target))")
            log("move_shown", edge: edge, rate: rate)
        case .still:
            onScreenLoop = nil
            physics?.setEdgeMovement(nil, duration: 0, isLoop: false)
            // No video to measure: the whole square catches the pointer,
            // as on a pose without a loop today.
            physics?.invalidateMaskInsets()
            onMaskInsetsChanged(nil)
            log("still_shown", details: ["clip": .string(clip)])
        }
    }

    private func reactionDone(_ name: String, used: Bool) {
        let requests = line.reactionDone(name)
        debugLastResult = "\(name) \(used ? "played" : "dropped")"
        log("reaction_done", details: [
            "input": .string(name),
            "used": .bool(used),
            "request_ids": .strings(requests.sorted())
        ])
        if !requests.isEmpty {
            onReactionFinished?(requests)
        }
    }

    private func failed(_ code: String, detail: String?) {
        if !isFirstFrameShown, Self.refusalCodes.contains(code) {
            print("[masko-agent] player refused \(prepared.config.name): \(code) \(detail ?? "")")
            log("delivery_refused", outcome: .failure, details: [
                "code": .string(code),
                "detail": .string(detail ?? "")
            ])
            isFailedStart = true
            onStartOutcome?(.refused(code: code, detail: detail))
            onStartOutcome = nil
            return
        }
        debugLastResult = "\(code) \(detail ?? "")"
        print("[masko-agent] player error \(code) \(detail ?? "")")
        log("player_error", outcome: .failure, details: [
            "code": .string(code),
            "detail": .string(detail ?? "")
        ])
        switch code {
        case "clip_failed", "clip_timeout", "missing_end":
            // The detail names the clip (player 0.1.4): an edge, or
            // `still:<pose>`.
            let edge = detail.flatMap { edgesById[$0] }
            let label: String
            if let edge {
                label = edge.isLoop
                    ? nodeName(edge.target)
                    : "\(nodeName(edge.source)) -> \(nodeName(edge.target))"
            } else {
                label = detail ?? "unknown"
            }
            AnalyticsService.shared.recordAnimationFailed(
                reason: code,
                label: label,
                isLoop: edge?.isLoop ?? false,
                animationId: detail,
                edgeId: edge?.id,
                nodeId: edge?.target ?? currentPose,
                origin: lastOrigin
            )
        default:
            break
        }
    }

    // MARK: - The same release again

    /// The library check found the release that already plays: no restart.
    /// A delivery with a newer lease replaces the player's links only.
    func adoptLinks(of candidate: MascotPreparedDelivery) {
        guard !isTornDown, prepared.isSameRelease(as: candidate) else { return }
        let localized = MascotPreparedDelivery.localized(candidate.document, timings: prepared.timings, cache: cache)
        let changed = localized != prepared.localized
        prepared = MascotPreparedDelivery(
            config: candidate.config,
            document: candidate.document,
            localized: localized,
            source: candidate.source ?? prepared.source,
            mascotKey: candidate.mascotKey,
            media: candidate.media,
            missing: candidate.missing,
            timings: prepared.timings
        )
        if changed {
            player.updateDelivery(localized)
            log("links_adopted")
        }
    }

    /// The first frame never came: show the new player anyway, so the card
    /// or the previous mascot never stays forever.
    func showWithoutFirstFrame() {
        presenter?.promote(player)
        log("first_frame_missing", outcome: .failure)
    }

    // MARK: - Teardown

    func tearDown() {
        guard !isTornDown else { return }
        let abandoned = line.abandonPendingFires()
        isTornDown = true
        mediaTask?.cancel()
        mediaTask = nil
        onStartOutcome = nil
        if let soundObserver {
            NotificationCenter.default.removeObserver(soundObserver)
            self.soundObserver = nil
        }
        // The player stays on screen until a newer one replaces it.
        presenter?.retire(player)
        log("player_retired")
        if !abandoned.isEmpty {
            onReactionFinished?(abandoned)
        }
    }

    // MARK: - Media and links

    /// After the start: checks the cached files once, and fetches the files
    /// still missing with growing pauses, handing the player its links again
    /// after each success so it retries the clips that failed.
    private func startMediaUpkeep() {
        mediaTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let broken = await cache.repairMascotMedia(self.prepared.media)
            var missing = Set(self.prepared.missing).union(broken)
            var attempt = 0
            while !missing.isEmpty, !Task.isCancelled, !self.isTornDown {
                if attempt > 0 {
                    let delay = self.mediaRetryDelays[min(attempt - 1, self.mediaRetryDelays.count - 1)]
                    try? await Task.sleep(nanoseconds: delay)
                    guard !Task.isCancelled, !self.isTornDown else { return }
                }
                attempt += 1
                let outcome = await cache.downloadMascotMedia(Array(missing), priority: .background)
                let stillMissing = Set(outcome.failed + outcome.expired)
                if !outcome.expired.isEmpty {
                    await self.refetchExpired(outcome.expired)
                }
                let remaining = Set(cache.missingMascotMedia(Array(stillMissing)))
                if remaining.count < missing.count {
                    self.player.updateDelivery(self.prepared.localized)
                    self.log("media_landed", details: ["remaining": .int(remaining.count)])
                }
                missing = remaining
            }
        }
    }

    /// Fetches files whose signed links expired with the links of a fresh
    /// delivery of the same release.
    private func refetchExpired(_ expired: [MascotMediaFile]) async {
        guard let source = prepared.source,
              case .delivery(let data)? = try? await source.fetchFreshDelivery(),
              var fresh = MascotDeliveryDocument(data: data) else { return }
        fresh.applyMacUpgrades()
        guard fresh.shape == prepared.document.shape else { return }
        MascotDeliveryLibrary.shared.save(delivery: data, for: prepared.config, source: source)
        let expiredKeys = Set(expired.map { VideoCache.cacheKey(for: $0.url) })
        let renewed = fresh.mediaFiles.filter { expiredKeys.contains(VideoCache.cacheKey(for: $0.url)) }
        _ = await cache.downloadMascotMedia(renewed, priority: .background)
    }

    /// The player's `getDelivery`: a fresh delivery of the same release with
    /// the same renames and local links, so only the lease changes. Another
    /// release is the update check's job: the player keeps its delivery and
    /// stops asking.
    private func freshLocalizedDelivery() async throws -> Data {
        guard let source = prepared.source else { throw MascotDeliveryFetchError.unavailable }
        let fetched = try await source.fetchFreshDelivery()
        guard !isTornDown else { throw CancellationError() }
        guard case .delivery(let data) = fetched,
              var fresh = MascotDeliveryDocument(data: data) else {
            log("link_refresh_unavailable")
            return withoutLease()
        }
        fresh.applyMacUpgrades()
        guard fresh.shape == prepared.document.shape else {
            log("link_refresh_new_release")
            onNewRelease?()
            return withoutLease()
        }
        MascotDeliveryLibrary.shared.save(delivery: data, for: prepared.config, source: source)
        let missing = cache.missingMascotMedia(fresh.mediaFiles)
        if !missing.isEmpty {
            Task { @MainActor [weak self, cache] in
                let outcome = await cache.downloadMascotMedia(missing, priority: .background)
                guard let self, !self.isTornDown, outcome.failed.count + outcome.expired.count < missing.count else {
                    return
                }
                self.player.updateDelivery(self.prepared.localized)
            }
        }
        log("link_refresh")
        return MascotPreparedDelivery.localized(fresh, timings: prepared.timings, cache: cache)
    }

    private func withoutLease() -> Data {
        guard var current = MascotDeliveryDocument(data: prepared.localized) else { return prepared.localized }
        current.removeDeliveryAccess()
        return current.data
    }

    // MARK: - Masks

    /// The clip's visible body, measured on the local file the player shows:
    /// clicks pass through the empty corners, the feet stand on the ground
    /// and bubbles dock to the body.
    private func updateMask(for edge: MaskoAnimationEdge) {
        guard let hevc = edge.videos.hevc, let remote = URL(string: hevc) else {
            physics?.invalidateMaskInsets()
            onMaskInsetsChanged(nil)
            return
        }
        physics?.invalidateMaskInsets()
        onMaskInsetsChanged(MascotPanelHitTestRegion(insets: .zero, isValid: false))
        let file = cache.localFile(for: remote)
        let size = currentMascotSize()
        let edgeId = edge.id
        Task { @MainActor [weak self] in
            if let cached = await MaskInsetsProvider.shared.cachedInsets(for: file) {
                self?.applyMask(cached, edgeId: edgeId, frameSize: size)
                return
            }
            let insets = await Task.detached(priority: .utility) {
                await MaskInsetsProvider.shared.requestInsets(for: file)
            }.value
            self?.applyMask(insets, edgeId: edgeId, frameSize: size)
        }
    }

    private func applyMask(_ normalized: NormalizedMaskInsets, edgeId: String, frameSize: CGFloat) {
        guard !isTornDown, onScreenClip == edgeId else { return }
        physics?.updateMaskInsets(normalized)
        let pixels = normalized.scaled(by: frameSize)
        debugMaskInsets = (pixels.top, pixels.bottom, pixels.left, pixels.right)
        onMaskInsetsChanged(MascotPanelHitTestRegion(insets: normalized, isValid: true))
    }

    // MARK: - Logs

    private func publishEdgeStarted(_ edge: MaskoAnimationEdge, isLooping: Bool) {
        let file = edge.videos.hevc.flatMap(URL.init(string:)).map(cache.localFile(for:))
        MascotPlaybackEvents.publishEdgeStarted(
            edge: edge,
            videoURL: file ?? URL(fileURLWithPath: "/"),
            isLooping: isLooping,
            config: prepared.config,
            bus: bus
        )
    }

    private func record(_ call: MascotPlayerInputLine.Call) {
        let text: String
        switch call {
        case let .setBool(name, value, instant): text = "set \(name) = \(value)\(instant ? " (instant)" : "")"
        case let .setNumber(name, value): text = "set \(name) = \(value)"
        case let .fire(name, instant): text = "fire \(name)\(instant ? " (instant)" : "")"
        }
        debugLastInput = text
        debugLastInputTime = Date()
        MaskoDeveloperTimeline.shared.emit(
            .canvasInputChanged,
            source: "mascot-player",
            level: .diagnostic,
            appId: lastOrigin?.appId,
            requestId: lastOrigin?.requestId,
            details: ["call": .string(text)]
        )
        #if DEBUG
        if ProcessInfo.processInfo.environment["MASKO_VERBOSE_TIMELINE_LOGS"] == "1" {
            print("[masko-agent] player: \(text)")
        }
        #endif
    }

    private func log(
        _ name: String,
        edge: MaskoAnimationEdge? = nil,
        rate: Double? = nil,
        outcome: MaskoTimelineOutcome = .success,
        details: [String: MaskoTimelineValue] = [:]
    ) {
        var fields = details
        fields["name"] = .string(name)
        fields["engine"] = .string("player")
        if let currentPose {
            fields["current_node_id"] = .string(currentPose)
            fields["current_node"] = .string(nodeName(currentPose))
        }
        if let edge {
            fields["edge_id"] = .string(edge.id)
            fields["source_node"] = .string(nodeName(edge.source))
            fields["target_node"] = .string(nodeName(edge.target))
            fields["is_loop_edge"] = .bool(edge.isLoop)
            fields["duration"] = .double(edge.duration)
        }
        if let rate {
            fields["playback_rate"] = .double(rate)
        }
        MaskoDeveloperTimeline.shared.emit(
            .mascotAnimationEvent,
            source: "mascot-player",
            level: .detail,
            outcome: outcome,
            appId: lastOrigin?.appId,
            requestId: lastOrigin?.requestId,
            details: fields
        )
    }

    private func nodeName(_ id: String) -> String {
        nodeNames[id] ?? id
    }

    /// The moves out of a pose, for the debug panel. The player decides
    /// which one plays; the panel only lists them.
    private func outgoingMoves(from pose: String) -> [String] {
        prepared.config.edges.compactMap { edge in
            guard edge.source == pose, !edge.isLoop else { return nil }
            let conditions = (edge.conditionGroups?.first(where: { !$0.isEmpty }) ?? edge.conditions ?? [])
                .map { "\($0.input) \($0.op) \($0.value.boolValue)" }
                .joined(separator: " & ")
            return "\(conditions.isEmpty ? "no condition" : conditions) → \(nodeName(edge.target))"
        }
    }
}

/// Starts the player's runtime with its physics, motion and hit-test wiring.
@MainActor
enum MascotPlayerRuntimeFactory {
    typealias MaskInsetsEffect = @MainActor (MascotPanelHitTestRegion?) -> Void

    struct Runtime {
        let runtime: MascotPlayerRuntime
        let physicsEngine: PhysicsEngine
    }

    static func start(
        prepared: MascotPreparedDelivery,
        model: MascotPlayerOverlayModel,
        activationId: UUID,
        mascotRect: NSRect,
        panelSize: CGFloat,
        currentMascotSize: @escaping @MainActor () -> CGFloat,
        onPositionChanged: @escaping @MainActor (CGPoint) -> Void,
        mascotInputBus: (any MascotInputBus)?,
        onMaskInsetsChanged: @escaping MaskInsetsEffect,
        onPlacementAnchorResolved: @escaping MaskInsetsEffect,
        makePlayer: @MainActor (Data, (@MainActor () async throws -> Data)?) -> any MascotPlayerDriving = { delivery, refresh in
            // The Mac always starts the mascot, whatever the canvas says.
            MaskoPlayer(delivery: delivery, autoPlay: true, getDelivery: refresh)
        }
    ) -> Runtime {
        let runtime = MascotPlayerRuntime(
            prepared: prepared,
            presenter: model.stage,
            bus: mascotInputBus,
            makePlayer: makePlayer
        )
        model.attach(runtime, activationId: activationId)
        let engine = PhysicsEngine()
        engine.configure(physics: prepared.config.physics, panelSize: panelSize)
        runtime.physics = engine
        runtime.onMaskInsetsChanged = onMaskInsetsChanged
        runtime.currentMascotSize = currentMascotSize
        resolvePlacementAnchor(
            config: prepared.config,
            onPlacementAnchorResolved: onPlacementAnchorResolved
        )
        engine.onCollision = { [weak runtime] report in
            runtime?.physicsCollision(report)
        }
        engine.onPositionChanged = { position in
            onPositionChanged(position)
        }
        engine.start(at: mascotRect.origin)
        return Runtime(runtime: runtime, physicsEngine: engine)
    }

    /// Resolve one placement anchor from the mascot's canonical resting loop.
    /// Active pose masks remain dynamic for hit testing and physics, but never
    /// become layout input for already-visible surfaces.
    static func resolvePlacementAnchor(
        config: MaskoAnimationConfig,
        onPlacementAnchorResolved: @escaping MaskInsetsEffect
    ) {
        guard let edge = config.canonicalInitialLoopEdge,
              let hevc = edge.videos.hevc,
              let url = URL(string: hevc) else {
            onPlacementAnchorResolved(nil)
            return
        }

        let resolved = VideoCache.shared.resolve(url)
        Task { @MainActor in
            if let cached = await MaskInsetsProvider.shared.cachedInsets(for: resolved) {
                onPlacementAnchorResolved(MascotPanelHitTestRegion(insets: cached, isValid: true))
                return
            }

            Task.detached(priority: .utility) {
                let insets = await MaskInsetsProvider.shared.requestInsets(for: resolved)
                await MainActor.run {
                    onPlacementAnchorResolved(MascotPanelHitTestRegion(insets: insets, isValid: true))
                }
            }
        }
    }
}
