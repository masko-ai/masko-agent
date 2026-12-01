import Foundation
import AppKit
import PostHog
#if canImport(IOKit)
import IOKit
#endif

struct MascotAnalyticsIdentity: Equatable {
    let name: String
    let id: UUID?
    let listingId: String?

    init(name: String, id: UUID? = nil, listingId: String? = nil) {
        self.name = name
        self.id = id
        self.listingId = listingId
    }
}

/// Wraps the PostHog Swift SDK with a thin, typed API. The desktop UUID is
/// PostHog's anonymous id; once the user signs in, the canonical Masko user id
/// becomes the PostHog distinct id. Email and name are never sent.
/// People turn it off with "Share anonymous usage" in the menu bar or
/// `MASKO_AGENT_ANALYTICS=0`.
final class AnalyticsService {

    static let shared = AnalyticsService()

    /// Mirrors `UserDefaults["analytics_enabled"]`. Default is true and is
    /// registered in `MaskoDesktopApp.applicationWillFinishLaunching`.
    private let optInKey = "analytics_enabled"

    /// Persisted between launches so we can detect a Sparkle update.
    private let lastSeenVersionKey = "analytics_last_seen_version"

    private var started = false
    private var sdkConfigured = false
    private var launchSignalsStarted = false
    private(set) var deviceId: String = ""
    private var linkedUser: LinkedUser?

    private init() {}

    // MARK: - Public API

    /// Initialise PostHog. Idempotent and cheap to
    /// call repeatedly. Safe to invoke from any thread - the SDK handles its
    /// own queueing internally. No-op if the user has opted out.
    func start() {
        guard !started else { return }
        started = true

        deviceId = loadOrCreateDeviceId()

        guard !Self.isRunningUnitTests else { return }
        guard isEnabled else { return }
        configurePostHogIfNeeded()
        applyStoredIdentity()
        startLaunchSignalsIfNeeded()
    }

    private func configurePostHogIfNeeded() {
        guard !sdkConfigured else { return }
        let config = PostHogConfig(projectToken: Constants.posthogApiKey, host: Constants.posthogHost)
        config.getAnonymousId = { fallback in
            UUID(uuidString: AnalyticsService.shared.deviceId) ?? fallback
        }
        config.captureApplicationLifecycleEvents = false
        config.captureScreenViews = false
        config.errorTrackingConfig.autoCapture = true
        config.errorTrackingConfig.inAppIncludes = [
            "masko",
            AppIdentity.bundleIdentifier,
        ]
        #if DEBUG
        config.debug = true
        #endif
        config.flushAt = 20
        config.flushIntervalSeconds = 30
        // Every event, autocaptured errors included, loses home folder paths
        // before it is stored or sent, and nothing goes out once the person
        // turned usage sharing off.
        config.setBeforeSend { event in
            guard AnalyticsService.shared.isEnabled else { return nil }
            event.properties = AnalyticsService.scrubbedPaths(event.properties) as? [String: Any] ?? event.properties
            return event
        }
        PostHogSDK.shared.setup(config)
        sdkConfigured = true
    }

    private func applyStoredIdentity() {
        if let storedUser = loadStoredUser() {
            applyLinkedUser(storedUser)
        } else {
            applyAnonymousIdentity()
        }
    }

    private func startLaunchSignalsIfNeeded() {
        guard !launchSignalsStarted else { return }
        launchSignalsStarted = true
        startUsageHeartbeatTimer()
        detectSparkleUpdate()

    }

    static let agentInstallIdKey = "agent_install_id"

    /// This install's id on masko.ai (from its token or a heartbeat). Every
    /// event then carries it, so app events join the server's
    /// agent_install_* events for the same install.
    func setAgentInstallId(_ id: String) {
        guard !id.isEmpty, UserDefaults.app.string(forKey: Self.agentInstallIdKey) != id else { return }
        UserDefaults.app.set(id, forKey: Self.agentInstallIdKey)
        guard !Self.isRunningUnitTests, started, isEnabled else { return }
        PostHogSDK.shared.register([Self.agentInstallIdKey: id])
    }

    /// Send an event. No-op when analytics are disabled.
    func track(_ event: AnalyticsEvent, properties: [String: Any] = [:]) {
        guard !Self.isRunningUnitTests else { return }
        if !started {
            start()
        }
        guard started, isEnabled else { return }
        PostHogSDK.shared.capture(event.rawValue, properties: eventProperties(merging: properties))
        trackDailyEngagementIfNeeded(trigger: event, properties: properties)
    }

    func flush() {
        guard !Self.isRunningUnitTests else { return }
        guard started, isEnabled else { return }
        PostHogSDK.shared.flush()
    }

    // MARK: - Error tracking

    private static let operationalErrorThrottle: TimeInterval = 3600
    private var lastOperationalErrorByKey: [String: Date] = [:]

    /// Sends handled failures to PostHog Error Tracking and a typed product
    /// event. Use for recoverable local failures that explain broken UX:
    /// probes, installers, permissions, and local tool commands.
    func captureOperationalError(
        _ error: Error,
        operation: String,
        properties: [String: Any] = [:],
        now: Date = Date()
    ) {
        guard !Self.isRunningUnitTests else { return }
        if !started {
            start()
        }
        guard started, isEnabled else { return }

        let key = operationalErrorKey(error: error, operation: operation, properties: properties)
        if let last = lastOperationalErrorByKey[key],
           now.timeIntervalSince(last) < Self.operationalErrorThrottle {
            return
        }
        lastOperationalErrorByKey[key] = now

        var payload = properties
        payload["operation"] = operation
        payload["error_type"] = String(describing: type(of: error))
        payload["error_message"] = sanitizeForAnalytics(error.localizedDescription)
        payload["handled"] = true
        payload["source"] = "desktop"

        let merged = eventProperties(merging: payload)
        PostHogSDK.shared.captureException(redactedError(error), properties: merged)
        PostHogSDK.shared.capture(AnalyticsEvent.operationalError.rawValue, properties: merged)
    }

    // MARK: - Session + usage signals

    /// Stable id for this app run, initialised when the singleton is created
    /// (app launch). Pairs `appLaunched` with `appBackgrounded` so a session's
    /// duration is derivable.
    let sessionId = UUID().uuidString
    private let sessionStart = Date()
    private var lastAgentEventBySession: [String: Date] = [:]
    private static let agentEventThrottle: TimeInterval = 300
    private static let usageHeartbeatInterval: TimeInterval = 300
    private static let maximumHeartbeatInterval: TimeInterval = usageHeartbeatInterval * 2
    private var usageHeartbeatTimer: Timer?
    private var lastUsageHeartbeatAt = Date()
    private let lastDailyActiveKey = "analytics.lastDailyActiveDay"
    private let lastDailyProductActiveKey = "analytics.lastDailyProductActiveDay"
    private let lastDailyHumanActiveKey = "analytics.lastDailyHumanActiveDay"
    private var screenLocked = false
    private var displayAsleep = false
    private var systemAsleep = false
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    /// Fire at most once per UTC calendar day so DAU/WAU/retention are real for
    /// a resident app that otherwise only signals on cold launch.
    func trackDailyActiveIfNeeded(now: Date = Date()) {
        let day = Self.dayFormatter.string(from: now)
        let marker = dailyMarker(day: day)
        guard UserDefaults.app.string(forKey: lastDailyActiveKey) != marker else { return }
        UserDefaults.app.set(marker, forKey: lastDailyActiveKey)
        track(.dailyActive)
    }

    private func trackDailyEngagementIfNeeded(
        trigger: AnalyticsEvent,
        properties: [String: Any],
        now: Date = Date()
    ) {
        guard trigger != .dailyProductActive, trigger != .dailyHumanActive else { return }
        let day = Self.dayFormatter.string(from: now)
        let marker = dailyMarker(day: day)
        let isHumanActivity = Self.isHumanActivityEvent(trigger, properties: properties)

        if (Self.productActivityEvents.contains(trigger) || isHumanActivity),
           UserDefaults.app.string(forKey: lastDailyProductActiveKey) != marker {
            UserDefaults.app.set(marker, forKey: lastDailyProductActiveKey)
            PostHogSDK.shared.capture(
                AnalyticsEvent.dailyProductActive.rawValue,
                properties: eventProperties(merging: ["trigger_event": trigger.rawValue])
            )
        }

        if isHumanActivity,
           UserDefaults.app.string(forKey: lastDailyHumanActiveKey) != marker {
            UserDefaults.app.set(marker, forKey: lastDailyHumanActiveKey)
            PostHogSDK.shared.capture(
                AnalyticsEvent.dailyHumanActive.rawValue,
                properties: eventProperties(merging: ["trigger_event": trigger.rawValue])
            )
        }
    }

    private func dailyMarker(day: String) -> String {
        let identity = linkedUser?.id ?? deviceId
        return "\(day)|\(identity)"
    }

    /// Coarse "the hook pipeline is alive" pulse: at most one per session per
    /// throttle window so high-frequency hooks don't flood PostHog. Also marks
    /// the day active (using an agent counts even without a fresh launch).
    func trackAgentEvent(
        source: String?,
        hookEventName: String?,
        sessionId: String?,
        assistant: String? = nil,
        assistantClientKind: String? = nil,
        now: Date = Date()
    ) {
        trackDailyActiveIfNeeded(now: now)
        let key = sessionId ?? "unknown"
        if let last = lastAgentEventBySession[key], now.timeIntervalSince(last) < Self.agentEventThrottle {
            return
        }
        lastAgentEventBySession[key] = now
        var properties: [String: Any] = [
            "source": source ?? "unknown",
            "hook_event_name": hookEventName ?? "unknown"
        ]
        if let assistant {
            properties["assistant"] = assistant
        }
        if let assistantClientKind {
            properties["assistant_client_kind"] = assistantClientKind
        }
        track(.agentEvent, properties: properties)
    }

    private func startUsageHeartbeatTimer() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.usageHeartbeatTimer == nil else { return }
            self.lastUsageHeartbeatAt = Date()
            self.usageHeartbeatTimer = Timer.scheduledTimer(withTimeInterval: Self.usageHeartbeatInterval, repeats: true) { [weak self] _ in
                self?.trackUsageHeartbeat()
            }
        }
    }

    func trackUsageHeartbeat(now: Date = Date()) {
        let elapsed = max(0, now.timeIntervalSince(lastUsageHeartbeatAt))
        lastUsageHeartbeatAt = now
        guard started, isEnabled else { return }
        guard sessionAvailableForAnalytics else { return }
        let bounded = Self.boundedAnalyticsInterval(
            elapsed: elapsed,
            maximum: Self.maximumHeartbeatInterval
        )
        trackDailyActiveIfNeeded(now: now)
        track(.usageHeartbeat, properties: [
            "session_id": sessionId,
            "elapsed_seconds": Int(bounded.counted),
            "raw_elapsed_seconds": Int(elapsed),
            "discarded_gap_seconds": Int(bounded.discarded),
            "overlay_active": visibleMascotName != nil,
            "screen_locked": screenLocked,
            "display_asleep": displayAsleep,
            "system_asleep": systemAsleep,
        ])
    }

    func setScreenLocked(_ value: Bool, now: Date = Date()) {
        applySessionState(screenLocked: value, reason: value ? "screen_locked" : "screen_unlocked", now: now)
    }

    func setDisplayAsleep(_ value: Bool, now: Date = Date()) {
        applySessionState(displayAsleep: value, reason: value ? "display_asleep" : "display_awake", now: now)
    }

    func setSystemAsleep(_ value: Bool, now: Date = Date()) {
        applySessionState(systemAsleep: value, reason: value ? "system_asleep" : "system_awake", now: now)
    }

    private func applySessionState(
        screenLocked nextScreenLocked: Bool? = nil,
        displayAsleep nextDisplayAsleep: Bool? = nil,
        systemAsleep nextSystemAsleep: Bool? = nil,
        reason: String,
        now: Date
    ) {
        let wasAvailable = sessionAvailableForAnalytics
        let willBeAvailable =
            !(nextScreenLocked ?? screenLocked) &&
            !(nextDisplayAsleep ?? displayAsleep) &&
            !(nextSystemAsleep ?? systemAsleep)

        if wasAvailable && !willBeAvailable {
            trackUsageHeartbeat(now: now)
            pauseMascotVisibility(reason: reason, now: now)
        }

        if let nextScreenLocked { screenLocked = nextScreenLocked }
        if let nextDisplayAsleep { displayAsleep = nextDisplayAsleep }
        if let nextSystemAsleep { systemAsleep = nextSystemAsleep }
        lastUsageHeartbeatAt = now

        if !wasAvailable && willBeAvailable {
            resumeMascotVisibility(reason: reason, now: now)
            trackDailyActiveIfNeeded(now: now)
        }
    }

    private var sessionAvailableForAnalytics: Bool {
        !screenLocked && !displayAsleep && !systemAsleep
    }

    /// Fire on quit so session duration is derivable. Best-effort flush since
    /// the process is about to exit.
    func trackSessionEnd(now: Date = Date()) {
        guard started, isEnabled else { return }
        stopMascotVisibility(reason: "session_end", now: now)
        flushMascotUsage(now: now)
        trackUsageHeartbeat(now: now)
        track(.appBackgrounded, properties: [
            "session_id": sessionId,
            "duration_ms": Int(now.timeIntervalSince(sessionStart) * 1000)
        ])
        PostHogSDK.shared.flush()
    }

    // MARK: - Mascot usage (requested vs played)

    // The mascot animates constantly (idle loops every few seconds, a reaction
    // on every agent hook), so one PostHog event per animation would flood the
    // project. Instead we count locally and flush a single rollup per ~5-minute
    // window: `desktop_mascot_requested` (demand, by source/family) and
    // `desktop_mascot_reacted` (what played, per mascot, by loop/transition).
    // All mutation below happens on the main actor (every call site is
    // @MainActor), matching the existing `lastAgentEventBySession` pattern.
    private static let mascotWindowInterval: TimeInterval = 300
    private var mascotWindowStart = Date()
    // Requested (demand) side.
    private var requestTotal = 0
    private var requestBySource: [String: Int] = [:]
    private var requestByFamily: [String: Int] = [:]
    private var actionRequestTotal = 0
    private var actionRequestCounts: [String: Int] = [:]
    private var actionRequestsBySource: [String: [String: Int]] = [:]
    // Selection belongs to AppStore. Playback belongs to the overlay runtime;
    // the two can briefly differ, so they are tracked separately.
    private var selectedMascot: MascotAnalyticsIdentity?
    private var playbackMascot: MascotAnalyticsIdentity?
    private var mascotActiveSince: Date?
    private var reactionsTotal = 0
    private var loopsTotal = 0
    private var transitionCounts: [String: Int] = [:]
    private var loopCounts: [String: Int] = [:]
    private var transitionCountsById: [String: Int] = [:]
    private var loopCountsById: [String: Int] = [:]
    private var transitionSecondsById: [String: TimeInterval] = [:]
    private var loopSecondsById: [String: TimeInterval] = [:]
    private var transitionLabelsById: [String: String] = [:]
    private var loopLabelsById: [String: String] = [:]
    private var currentAnimationSegment: AnimationSegment?
    // Health side: animations that should have played but did not.
    private var failuresTotal = 0
    private var failuresByReason: [String: Int] = [:]
    private var failuresByLabel: [String: Int] = [:]
    private var sentPerformanceResolutionKeys = Set<String>()
    private var recordedPlaybackKeys = Set<String>()
    private static let exactMascotTelemetryCacheLimit = 2_048

    private struct AnimationSegment {
        let id: String
        let label: String
        let isLoop: Bool
        var startedAt: Date
    }

    // Visible time is intentionally tied to the product state, not pixel
    // inspection: a mascot is visible while the mascot overlay is active with a
    // known mascot. This keeps the report metric stable and explainable.
    private static let mascotVisibilityRollupInterval: TimeInterval = 60
    private static let maximumMascotVisibilityInterval: TimeInterval = mascotVisibilityRollupInterval * 2
    private var mascotVisibilityTimer: Timer?
    private var visibleMascotSessionId: String?
    private var visibleMascotName: String?
    private var visibleMascotId: String?
    private var visibleMascotListingId: String?
    private var visibleMascotStartedAt: Date?
    private var visibleMascotLastFlushAt: Date?
    private var visibleMascotStartReason: String?

    func setSelectedMascot(_ identity: MascotAnalyticsIdentity?) {
        selectedMascot = normalizedMascotIdentity(identity)
    }

    /// Set only after the overlay chooses the graph it will display. This is
    /// intentionally separate from library selection because the visible
    /// graph can briefly differ from the selected mascot.
    func setVisibleMascot(_ identity: MascotAnalyticsIdentity?) {
        let identity = normalizedMascotIdentity(identity)
        guard identity != playbackMascot else { return }
        if playbackMascot != nil {
            trackUsageHeartbeat()
            flushMascotUsage()
        }
        playbackMascot = identity
        mascotActiveSince = (identity == nil) ? nil : Date()

        if visibleMascotSessionId != nil, visibleMascotName == identity?.name {
            visibleMascotId = identity?.id?.uuidString
            visibleMascotListingId = identity?.listingId
        }
    }

    /// Start measuring visible mascot duration. Call this after the overlay
    /// has committed and marked itself active, not during config preparation.
    func startMascotVisibility(name: String?, id: UUID? = nil, listingId: String? = nil, reason: String, now: Date = Date()) {
        let normalizedName = normalizedAnalyticsValue(name)
        guard let normalizedName else {
            stopMascotVisibility(reason: "missing_mascot", now: now)
            return
        }

        let normalizedId = id?.uuidString ??
            (normalizedName == playbackMascot?.name ? playbackMascot?.id?.uuidString : nil)
        let normalizedListingId = normalizedAnalyticsValue(listingId) ??
            (normalizedName == playbackMascot?.name ? playbackMascot?.listingId : nil)

        if visibleMascotName == normalizedName,
           visibleMascotId == normalizedId,
           visibleMascotListingId == normalizedListingId {
            resumeMascotVisibility(reason: reason, now: now)
            return
        }

        pauseMascotVisibility(reason: "mascot_replaced", now: now)
        visibleMascotName = normalizedName
        visibleMascotId = normalizedId
        visibleMascotListingId = normalizedListingId
        visibleMascotStartReason = reason
        resumeMascotVisibility(reason: reason, now: now)
    }

    /// Stop measuring visible mascot duration and send the final partial
    /// rollup. Safe to call repeatedly.
    func stopMascotVisibility(reason: String, now: Date = Date()) {
        pauseMascotVisibility(reason: reason, now: now)
        visibleMascotName = nil
        visibleMascotId = nil
        visibleMascotListingId = nil
        visibleMascotStartReason = nil
    }

    private func pauseMascotVisibility(reason: String, now: Date) {
        flushMascotVisibility(reason: reason, now: now)
        mascotVisibilityTimer?.invalidate()
        mascotVisibilityTimer = nil
        visibleMascotSessionId = nil
        visibleMascotStartedAt = nil
        visibleMascotLastFlushAt = nil
    }

    private func resumeMascotVisibility(reason: String, now: Date) {
        guard sessionAvailableForAnalytics,
              visibleMascotSessionId == nil,
              visibleMascotName != nil else { return }
        visibleMascotSessionId = UUID().uuidString
        visibleMascotStartedAt = now
        visibleMascotLastFlushAt = now
        visibleMascotStartReason = reason
        scheduleMascotVisibilityTimer()
    }

    private func scheduleMascotVisibilityTimer() {
        let timerSessionId = visibleMascotSessionId
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.mascotVisibilityTimer == nil,
                  self.visibleMascotSessionId == timerSessionId else { return }
            self.mascotVisibilityTimer = Timer.scheduledTimer(withTimeInterval: Self.mascotVisibilityRollupInterval, repeats: true) { [weak self] _ in
                self?.flushMascotVisibility(reason: "interval")
            }
        }
    }

    private func flushMascotVisibility(reason: String, now: Date = Date()) {
        guard let sessionId = visibleMascotSessionId,
              let mascotName = visibleMascotName,
              let startedAt = visibleMascotStartedAt,
              let lastFlushAt = visibleMascotLastFlushAt else {
            return
        }

        let elapsed = max(0, now.timeIntervalSince(lastFlushAt))
        guard elapsed > 0 else { return }
        visibleMascotLastFlushAt = now
        let bounded = Self.boundedAnalyticsInterval(
            elapsed: elapsed,
            maximum: Self.maximumMascotVisibilityInterval
        )
        let countedStart = now.addingTimeInterval(-bounded.counted)

        guard started, isEnabled else { return }
        var properties: [String: Any] = [
            "session_id": self.sessionId,
            "visibility_session_id": sessionId,
            "mascot_name": mascotName,
            "visible_ms": Int(bounded.counted * 1000),
            "window_start_ms": Int(countedStart.timeIntervalSince1970 * 1000),
            "window_end_ms": Int(now.timeIntervalSince1970 * 1000),
            "window_seconds": Int(bounded.counted),
            "raw_window_start_ms": Int(lastFlushAt.timeIntervalSince1970 * 1000),
            "raw_window_seconds": Int(elapsed),
            "discarded_gap_ms": Int(bounded.discarded * 1000),
            "visible_session_elapsed_ms": Int(now.timeIntervalSince(startedAt) * 1000),
            "start_reason": visibleMascotStartReason ?? "unknown",
            "flush_reason": reason,
            "screen_locked": screenLocked,
            "display_asleep": displayAsleep,
            "system_asleep": systemAsleep,
        ]
        if let visibleMascotId {
            properties["active_mascot_id"] = visibleMascotId
        }
        if let visibleMascotListingId {
            properties["active_mascot_listing_id"] = visibleMascotListingId
        }
        track(.mascotVisibleRollup, properties: properties)
    }

    /// A behavior was requested of the mascot (arbiter `.resolved` stage).
    /// `source` is who asked (agent id, app id, "environment", ...); `family`
    /// is the behavior family when present.
    func recordBehaviorRequested(source: String?, family: String?, now: Date = Date()) {
        guard started, isEnabled else { return }
        rotateMascotWindowIfNeeded(now)
        requestTotal += 1
        let resolvedSource = (source?.isEmpty == false) ? source! : "unknown"
        requestBySource[resolvedSource, default: 0] += 1
        if let family, !family.isEmpty {
            requestByFamily[family, default: 0] += 1
        }
    }

    /// A performance that did not play as asked (`fallback` or
    /// `unsupported`), once per request and outcome. A delivered one sends
    /// nothing: the five-minute rollups already count what played.
    func recordMascotPerformanceResolved(
        resolutionId: String,
        request: MascotRequestedInput,
        requestedInput: String,
        deliveredInput: String?,
        deliveryOutcome: String
    ) {
        guard Self.admitsPerformanceResolution(
            requestId: request.id,
            deliveryOutcome: deliveryOutcome,
            sent: &sentPerformanceResolutionKeys
        ) else { return }
        track(
            .mascotPerformanceResolved,
            properties: Self.mascotPerformanceResolutionProperties(
                resolutionId: resolutionId,
                request: request,
                requestedInput: requestedInput,
                deliveredInput: deliveredInput,
                deliveryOutcome: deliveryOutcome
            )
        )
    }

    /// Whether a performance resolution is sent: only `fallback` and
    /// `unsupported`, each request id and outcome once. `sent` remembers what
    /// was admitted.
    static func admitsPerformanceResolution(
        requestId: String,
        deliveryOutcome: String,
        sent: inout Set<String>
    ) -> Bool {
        guard deliveryOutcome == "fallback" || deliveryOutcome == "unsupported" else { return false }
        return rememberExactMascotTelemetryKey("\(requestId)|\(deliveryOutcome)", in: &sent)
    }

    static func mascotPerformanceResolutionProperties(
        resolutionId: String,
        request: MascotRequestedInput,
        requestedInput: String,
        deliveredInput: String?,
        deliveryOutcome: String
    ) -> [String: Any] {
        var properties: [String: Any] = [
            "resolution_id": resolutionId,
            "request_id": request.id,
            "requested_input": requestedInput,
            "delivery_outcome": deliveryOutcome,
            "input_source": request.source,
            "personality_changed_input": deliveredInput.map { $0 != requestedInput } ?? false,
            "input_lifetime": request.inputLifetime.rawValue
        ]
        if let deliveredInput {
            properties["delivered_input"] = deliveredInput
        }
        if let appId = request.appId {
            properties["source_app_id"] = appId
        }
        return properties
    }

    /// A mascot-specific action was requested. Actions are demand-side, so they
    /// ride with `desktop_mascot_requested` rather than the played animation
    /// rollup. The canvas may later fall back to a behavior if the active mascot
    /// does not implement the action.
    func recordActionRequested(source: String?, action: String?, now: Date = Date()) {
        guard started, isEnabled else { return }
        guard let action, !action.isEmpty else { return }
        rotateMascotWindowIfNeeded(now)
        let resolvedSource = (source?.isEmpty == false) ? source! : "unknown"
        actionRequestTotal += 1
        actionRequestCounts[action, default: 0] += 1
        actionRequestsBySource[resolvedSource, default: [:]][action, default: 0] += 1
    }

    /// An animation actually played at the canvas sink. `id` is stable for
    /// aggregation; `label` is stored alongside it for readable reports.
    func recordAnimationPlayed(
        id: String,
        label: String,
        isLoop: Bool,
        now: Date = Date()
    ) {
        guard started, isEnabled else { return }
        rotateMascotWindowIfNeeded(now)
        accrueCurrentAnimationSegment(until: now)
        if isLoop {
            loopsTotal += 1
            loopCounts[label, default: 0] += 1
            loopCountsById[id, default: 0] += 1
            loopLabelsById[id] = label
        } else {
            reactionsTotal += 1
            transitionCounts[label, default: 0] += 1
            transitionCountsById[id, default: 0] += 1
            transitionLabelsById[id] = label
        }
        currentAnimationSegment = AnimationSegment(id: id, label: label, isLoop: isLoop, startedAt: now)
    }

    /// An animation that should have played did not (video missing, or the
    /// transition stalled and snapped). `reason` is a short cause; `label` is
    /// the "source -> target" transition. The Health-side broken signal.
    func recordAnimationFailed(
        reason: String,
        label: String,
        isLoop: Bool = false,
        animationId: String? = nil,
        edgeId: String? = nil,
        nodeId: String? = nil,
        origin: MascotInputOrigin? = nil,
        now: Date = Date()
    ) {
        guard started, isEnabled else { return }
        rotateMascotWindowIfNeeded(now)
        failuresTotal += 1
        failuresByReason[reason, default: 0] += 1
        failuresByLabel[label, default: 0] += 1

        guard let origin,
              let resolutionId = origin.resolutionId else { return }
        let resolvedAnimationId = animationId ?? edgeId ?? nodeId ?? label
        let failureKey = [resolutionId, resolvedAnimationId, "failed", reason].joined(separator: "|")
        guard Self.rememberExactMascotTelemetryKey(failureKey, in: &recordedPlaybackKeys) else { return }
        var properties = Self.mascotPlaybackProperties(
            animationId: resolvedAnimationId,
            animationLabel: label,
            isLoop: isLoop,
            edgeId: edgeId,
            nodeId: nodeId,
            origin: origin
        )
        properties["playback_outcome"] = "failed"
        properties["failure_reason"] = reason
        track(.mascotPlaybackFailed, properties: properties)
    }

    static func mascotPlaybackProperties(
        animationId: String,
        animationLabel: String,
        isLoop: Bool,
        edgeId: String?,
        nodeId: String?,
        origin: MascotInputOrigin
    ) -> [String: Any] {
        var properties: [String: Any] = [
            "request_id": origin.requestId,
            "animation_id": animationId,
            "animation_label": animationLabel,
            "playback_kind": isLoop ? "loop" : "transition",
            "is_loop": isLoop
        ]
        if let resolutionId = origin.resolutionId {
            properties["resolution_id"] = resolutionId
        }
        if let requestedInput = origin.requestedInput {
            properties["requested_input"] = requestedInput
        }
        if let deliveredInput = origin.deliveredInput {
            properties["delivered_input"] = deliveredInput
        }
        if let appId = origin.appId {
            properties["source_app_id"] = appId
        }
        if let inputSource = origin.inputSource {
            properties["input_source"] = inputSource
        }
        if let edgeId {
            properties["edge_id"] = edgeId
        }
        if let nodeId {
            properties["node_id"] = nodeId
        }
        return properties
    }

    private static func rememberExactMascotTelemetryKey(
        _ key: String,
        in keys: inout Set<String>
    ) -> Bool {
        if keys.count >= Self.exactMascotTelemetryCacheLimit {
            keys.removeAll(keepingCapacity: true)
        }
        return keys.insert(key).inserted
    }

    private func rotateMascotWindowIfNeeded(_ now: Date) {
        if now.timeIntervalSince(mascotWindowStart) >= Self.mascotWindowInterval {
            flushMascotUsage(now: now)
        }
    }

    /// Emit the windowed requested + reacted rollups (when there is activity)
    /// and reset the window. Safe to call at any time; no-ops the send when
    /// analytics are disabled but always clears the counters.
    func flushMascotUsage(now: Date = Date()) {
        if started, isEnabled {
            accrueCurrentAnimationSegment(until: now)
            // The window this rollup covers. PostHog's own event timestamp is
            // the send time (~window end); these make the period explicit so
            // per-minute rates don't depend on ingestion timing.
            let window: [String: Any] = [
                "window_start_ms": Int(mascotWindowStart.timeIntervalSince1970 * 1000),
                "window_end_ms": Int(now.timeIntervalSince1970 * 1000),
                "window_seconds": Int(now.timeIntervalSince(mascotWindowStart))
            ]
            if requestTotal > 0 || actionRequestTotal > 0 {
                track(.mascotRequested, properties: window.merging([
                    "count": requestTotal,
                    "action_count": actionRequestTotal,
                    "sources": requestBySource,
                    "families": requestByFamily,
                    "action_counts_by_name": actionRequestCounts,
                    "requested_actions_by_source": actionRequestsBySource
                ]) { _, new in new })
            }
            if reactionsTotal > 0 || loopsTotal > 0 || !loopSecondsById.isEmpty || !transitionSecondsById.isEmpty {
                var properties: [String: Any] = window
                properties["reactions"] = reactionsTotal
                properties["loops"] = loopsTotal
                properties["loop_counts"] = loopCounts
                properties["transition_counts"] = transitionCounts
                properties["loop_counts_by_id"] = loopCountsById
                properties["transition_counts_by_id"] = transitionCountsById
                properties["loop_seconds_by_id"] = roundedSeconds(loopSecondsById)
                properties["transition_seconds_by_id"] = roundedSeconds(transitionSecondsById)
                properties["loop_labels_by_id"] = loopLabelsById
                properties["transition_labels_by_id"] = transitionLabelsById
                // How long this mascot was the active selection during the
                // window, capped at the window length so a long idle/away gap
                // before the next event cannot inflate it. Sum per (user,
                // mascot) for true per-mascot usage time.
                if playbackMascot != nil {
                    let since = mascotActiveSince ?? mascotWindowStart
                    let elapsed = now.timeIntervalSince(max(mascotWindowStart, since))
                    properties["active_ms"] = Int(min(max(0, elapsed), Self.mascotWindowInterval) * 1000)
                }
                if let playbackMascot {
                    properties["mascot_name"] = playbackMascot.name
                }
                track(.mascotReacted, properties: properties)
            }
            if failuresTotal > 0 {
                var properties: [String: Any] = window
                properties["count"] = failuresTotal
                properties["reasons"] = failuresByReason
                properties["transitions"] = failuresByLabel
                if let playbackMascot {
                    properties["mascot_name"] = playbackMascot.name
                }
                track(.mascotAnimationFailed, properties: properties)
            }
        }
        requestTotal = 0
        requestBySource.removeAll()
        requestByFamily.removeAll()
        actionRequestTotal = 0
        actionRequestCounts.removeAll()
        actionRequestsBySource.removeAll()
        reactionsTotal = 0
        loopsTotal = 0
        loopCounts.removeAll()
        transitionCounts.removeAll()
        loopCountsById.removeAll()
        transitionCountsById.removeAll()
        loopSecondsById.removeAll()
        transitionSecondsById.removeAll()
        loopLabelsById.removeAll()
        transitionLabelsById.removeAll()
        failuresTotal = 0
        failuresByReason.removeAll()
        failuresByLabel.removeAll()
        mascotWindowStart = now
        if var currentAnimationSegment {
            currentAnimationSegment.startedAt = now
            self.currentAnimationSegment = currentAnimationSegment
        }
    }

    private func accrueCurrentAnimationSegment(until now: Date) {
        guard var segment = currentAnimationSegment else { return }
        let seconds = max(0, now.timeIntervalSince(segment.startedAt))
        if seconds > 0 {
            if segment.isLoop {
                loopSecondsById[segment.id, default: 0] += seconds
                loopLabelsById[segment.id] = segment.label
            } else {
                transitionSecondsById[segment.id, default: 0] += seconds
                transitionLabelsById[segment.id] = segment.label
            }
        }
        segment.startedAt = now
        currentAnimationSegment = segment
    }

    private func roundedSeconds(_ values: [String: TimeInterval]) -> [String: Double] {
        values.mapValues { seconds in
            (seconds * 100).rounded() / 100
        }
    }

    /// On unless the person turned off "Share anonymous usage" in the menu
    /// bar, or set `MASKO_AGENT_ANALYTICS=0`.
    var isEnabled: Bool {
        !Self.disabledByEnvironment && UserDefaults.app.bool(forKey: optInKey)
    }

    /// The menu bar switch. Writes the preference, and starts or stops
    /// PostHog right away: once off, nothing is captured or sent, error
    /// autocapture included, until it is turned on again.
    func setEnabled(_ enabled: Bool) {
        UserDefaults.app.set(enabled, forKey: optInKey)
        guard !Self.isRunningUnitTests else { return }
        if isEnabled {
            guard started else { return start() }
            configurePostHogIfNeeded()
            PostHogSDK.shared.optIn()
            applyStoredIdentity()
            startLaunchSignalsIfNeeded()
        } else if sdkConfigured {
            // close() also drops the events still waiting to be sent.
            PostHogSDK.shared.optOut()
            PostHogSDK.shared.close()
            sdkConfigured = false
        }
    }

    static var disabledByEnvironment: Bool {
        let value = ProcessInfo.processInfo.environment["MASKO_AGENT_ANALYTICS"]?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["0", "false", "off", "no"].contains(value ?? "")
    }

    /// Switch this device from anonymous tracking to the signed-in Masko
    /// user id. Only the id is sent: never the email or the name.
    func linkToUser(userId: String) {
        if !started {
            start()
        }
        guard started, isEnabled else { return }
        applyLinkedUser(LinkedUser(id: userId))
    }

    /// Clear identified user and revert to anonymous device tracking.
    /// Called when the stored session is cleared.
    func unlinkUser() {
        guard started, isEnabled else { return }
        PostHogSDK.shared.reset()
        applyAnonymousIdentity()
    }

    // MARK: - Device identity

    private var deviceIdPath: String {
        NSHomeDirectory() + "/.masko-agent/device-id"
    }

    private func loadOrCreateDeviceId() -> String {
        let path = deviceIdPath
        if let existing = try? String(contentsOfFile: path, encoding: .utf8) {
            let trimmed = existing.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        let id = UUID().uuidString
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? id.write(toFile: path, atomically: true, encoding: .utf8)
        return id
    }

    // MARK: - Device properties

    private func deviceProperties() -> [String: Any] {
        let info = Bundle.main.infoDictionary ?? [:]
        let appVersion = info["CFBundleShortVersionString"] as? String ?? "unknown"
        let buildNumber = info["CFBundleVersion"] as? String ?? "?"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let osMajor: String = {
            let v = ProcessInfo.processInfo.operatingSystemVersion
            return "\(v.majorVersion).\(v.minorVersion)"
        }()
        let locale = Locale.current.identifier
        let arch: String = {
            #if arch(arm64)
            return "arm64"
            #elseif arch(x86_64)
            return "x86_64"
            #else
            return "unknown"
            #endif
        }()

        return [
            "device": "macos_desktop",
            "device_id": deviceId,
            "app_version": appVersion,
            "build_number": buildNumber,
            "os_version": osVersion,
            "os_major": osMajor,
            "locale": locale,
            "arch": arch,
        ]
    }

    private struct LinkedUser {
        let id: String
    }

    private func loadStoredUser() -> LinkedUser? {
        guard let id = UserDefaults.app.string(forKey: "auth_user_id"), !id.isEmpty else {
            return nil
        }
        return LinkedUser(id: id)
    }

    private func applyAnonymousIdentity() {
        linkedUser = nil
        PostHogSDK.shared.register(baseEventProperties())
    }

    private func applyLinkedUser(_ user: LinkedUser) {
        linkedUser = user

        let currentDistinctId = PostHogSDK.shared.getDistinctId()
        if !currentDistinctId.isEmpty, currentDistinctId != user.id {
            // Builds before this identity migration identified the desktop UUID
            // itself. The iOS SDK will not switch distinct ids after that, so
            // reset first and then identify with the real Masko user id.
            PostHogSDK.shared.reset()
        }

        PostHogSDK.shared.register(identityEventProperties(for: user))
        PostHogSDK.shared.identify(user.id, userProperties: personProperties(for: user))
    }

    private func baseEventProperties() -> [String: Any] {
        var properties: [String: Any] = [
            "device": "macos_desktop",
            "device_id": deviceId,
            "analytics_schema_version": 2,
            Self.productPropertyKey: AppIdentity.analyticsProduct,
        ]
        if let installId = UserDefaults.app.string(forKey: Self.agentInstallIdKey) {
            properties[Self.agentInstallIdKey] = installId
        }
        #if DEBUG
        properties["analytics_environment"] = "development"
        #else
        properties["analytics_environment"] = "production"
        #endif
        properties.merge(
            Self.mascotIdentityEventProperties(
                selected: selectedMascot,
                visible: playbackMascot
            )
        ) { _, identityValue in identityValue }
        return properties
    }

    static func mascotIdentityEventProperties(
        selected: MascotAnalyticsIdentity?,
        visible: MascotAnalyticsIdentity?
    ) -> [String: Any] {
        var properties: [String: Any] = [:]
        if let visible {
            properties["mascot_name"] = visible.name
            if let id = visible.id?.uuidString {
                properties["active_mascot_id"] = id
                properties["visible_mascot_id"] = id
            }
            if let listingId = visible.listingId {
                properties["active_mascot_listing_id"] = listingId
                properties["visible_mascot_listing_id"] = listingId
            }
        }
        if let selected {
            properties["selected_mascot_name"] = selected.name
            if let id = selected.id?.uuidString {
                properties["selected_mascot_id"] = id
            }
            if let listingId = selected.listingId {
                properties["selected_mascot_listing_id"] = listingId
            }
        }
        return properties
    }

    private func identityEventProperties(for user: LinkedUser) -> [String: Any] {
        var properties = baseEventProperties()
        properties["user_id"] = user.id
        return properties
    }

    private func personProperties(for user: LinkedUser) -> [String: Any] {
        var properties = deviceProperties()
        properties["user_id"] = user.id
        properties["paired_at"] = ISO8601DateFormatter().string(from: Date())
        return properties
    }

    private func currentIdentityEventProperties() -> [String: Any] {
        if let linkedUser {
            return identityEventProperties(for: linkedUser)
        }
        return baseEventProperties()
    }

    private func eventProperties(merging properties: [String: Any]) -> [String: Any] {
        Self.mergeEventProperties(
            identity: currentIdentityEventProperties(),
            event: properties
        )
    }

    /// Masko for Mac sends to the same PostHog project. `product` tells the
    /// two apart, so every event carries it and no event property can
    /// replace it.
    static let productPropertyKey = "product"

    static func mergeEventProperties(
        identity: [String: Any],
        event: [String: Any]
    ) -> [String: Any] {
        var merged = identity.merging(event) { _, eventValue in eventValue }
        merged[productPropertyKey] = AppIdentity.analyticsProduct
        return merged
    }

    static func boundedAnalyticsInterval(
        elapsed: TimeInterval,
        maximum: TimeInterval
    ) -> (counted: TimeInterval, discarded: TimeInterval) {
        let normalizedElapsed = max(0, elapsed)
        let normalizedMaximum = max(0, maximum)
        let counted = min(normalizedElapsed, normalizedMaximum)
        return (counted, max(0, normalizedElapsed - counted))
    }

    static func isHumanActivityEvent(
        _ event: AnalyticsEvent,
        properties: [String: Any]
    ) -> Bool {
        guard humanActivityEvents.contains(event) else { return false }
        if event == .appLifecycleChanged {
            // The debug API turns apps on and off without a click.
            return properties["source"] as? String != "debug_api"
        }
        return true
    }

    private static let productActivityEvents: Set<AnalyticsEvent> = [
        .agentEvent,
        .permissionShown,
    ]

    /// Every click counts, whether it sends a click event or a result
    /// event. `desktop_permission_dismissed` stays out: two of its
    /// reasons are not clicks.
    private static let humanActivityEvents: Set<AnalyticsEvent> = [
        .permissionApproved,
        .permissionDenied,
        .notificationOpened,
        .notificationActionClicked,
        .radialMenuOpened,
        .radialMenuActionSelected,
        .overlayContextMenuOpened,
        .overlayContextActionClicked,
        .sessionSwitcherConfirmed,
        .mascotInteractionRollup,
        .mascotPauseChanged,
        .jumpedToAgent,
        .appLifecycleChanged,
        .updateBannerClicked,
        .soundMuteChanged,
        .loginItemChanged,
    ]

    private static var isRunningUnitTests: Bool {
        NSClassFromString("XCTestCase") != nil ||
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private func normalizedMascotIdentity(
        _ identity: MascotAnalyticsIdentity?
    ) -> MascotAnalyticsIdentity? {
        guard let identity, let name = normalizedAnalyticsValue(identity.name) else {
            return nil
        }
        return MascotAnalyticsIdentity(
            name: name,
            id: identity.id,
            listingId: normalizedAnalyticsValue(identity.listingId)
        )
    }

    private func normalizedAnalyticsValue(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private func operationalErrorKey(
        error: Error,
        operation: String,
        properties: [String: Any]
    ) -> String {
        let ideCommand = properties["ide_command"] as? String ?? ""
        return [
            operation,
            ideCommand,
            String(describing: type(of: error)),
            sanitizeForAnalytics(error.localizedDescription),
        ].joined(separator: "|")
    }

    /// The error as PostHog will see it: same domain and code, with the
    /// person's home folder taken out of its message.
    private func redactedError(_ error: Error) -> Error {
        let ns = error as NSError
        return NSError(domain: ns.domain, code: ns.code, userInfo: [
            NSLocalizedDescriptionKey: sanitizeForAnalytics(error.localizedDescription, maxLength: 1000),
        ])
    }

    /// Replaces home folder paths in every string of a property tree.
    nonisolated static func scrubbedPaths(_ value: Any) -> Any {
        switch value {
        case let text as String:
            return text
                .replacingOccurrences(of: NSHomeDirectory(), with: "~")
                .replacingOccurrences(of: "/Users/[^/\\s]+", with: "/Users/~", options: .regularExpression)
        case let dictionary as [String: Any]:
            return dictionary.mapValues { scrubbedPaths($0) }
        case let array as [Any]:
            return array.map { scrubbedPaths($0) }
        default:
            return value
        }
    }

    private func sanitizeForAnalytics(_ value: String, maxLength: Int = 240) -> String {
        var sanitized = value.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        sanitized = sanitized.replacingOccurrences(
            of: "/Users/[^/\\s]+",
            with: "/Users/~",
            options: .regularExpression
        )
        if sanitized.count > maxLength {
            sanitized = String(sanitized.prefix(maxLength)) + "..."
        }
        return sanitized
    }

    // MARK: - Sparkle update detection

    /// Compare the current bundle version to the last persisted one. If they
    /// differ we either just installed for the first time or a Sparkle update
    /// was applied between launches. Fires `updateInstalled` so we can build a
    /// "what version did this user just upgrade to" insight in PostHog.
    private func detectSparkleUpdate() {
        let info = Bundle.main.infoDictionary ?? [:]
        let currentVersion = info["CFBundleShortVersionString"] as? String ?? "unknown"
        let previousVersion = UserDefaults.app.string(forKey: lastSeenVersionKey)

        if let previousVersion, previousVersion != currentVersion {
            track(.updateInstalled, properties: [
                "from_version": previousVersion,
                "to_version": currentVersion,
            ])
        }
        UserDefaults.app.set(currentVersion, forKey: lastSeenVersionKey)
    }
}
