#if DEBUG
import Foundation
import os

/// Lightweight performance monitor for detecting hangs, excessive re-renders,
/// and memory issues. Only compiled in DEBUG builds — zero cost in release.
///
/// Usage:
///   PerfMonitor.shared.start()          // Call once at app launch
///   PerfMonitor.shared.track(.setFrame)  // Increment event counter
///
/// Reads live stats via `PerfMonitor.shared.snapshot()`
@MainActor
final class PerfMonitor {
    static let shared = PerfMonitor()

    // MARK: - Event Types

    enum Event: String, CaseIterable {
        case setFrame = "setFrame"
        case setFrameOrigin = "setFrameOrigin"
        case syncPermissionPanel = "syncPermissionPanel"
        case viewBodyStatsHUD = "viewBody.StatsHUD"
        case viewBodyDebugHUD = "viewBody.DebugHUD"
        case viewBodyStatsOverlay = "viewBody.StatsOverlay"
        case sessionWatcherCallback = "session.watcherCallback"
        case sessionChangedFile = "session.changedFile"
        case sessionReconciliation = "session.reconciliation"
        case claudeInitialScan = "claude.initialScan"
        case codexInitialScan = "codex.initialScan"
        case connectorLeaseStart = "connector.leaseStart"
        case connectorLeaseStop = "connector.leaseStop"
        case connectorLeaseStartFailure = "connector.leaseStartFailure"
        case physicsUpdate = "physics.update"
        case savePosition = "overlay.savePosition"
        case motionReading = "motion.reading"
        case motionTiltInput = "motion.tiltInput"
        case videoCacheBatchPreparation = "videoCache.batchPreparation"
        case videoPlayerLoad = "videoPlayer.load"
    }

    // MARK: - Snapshot (read-only stats for display)

    struct Snapshot {
        let countsPerSecond: [Event: Int]
        let slowDurationsMs: [Event: Double]
        let mainQueueDelayMs: Double   // longest main-queue response delay in current window
        let memoryMB: Double            // RSS in MB
        let livingAVPlayers: Int
        let overlayAVPlayers: Int
    }

    enum AVPlayerOwner: String, CaseIterable {
        case mascotPlayer = "overlay.mascotPlayer"
        case other = "other"
    }

    // MARK: - Private state

    private var counters: [Event: Int] = [:]
    private var previousCounters: [Event: Int] = [:]
    private var ratesPerSecond: [Event: Int] = [:]
    private var slowDurationsMs: [Event: Double] = [:]
    private var latestSlowDurationsMs: [Event: Double] = [:]

    private var stallDetectionTimer: DispatchSourceTimer?
    private var lastMainThreadPing: CFAbsoluteTime = 0
    private var worstMainQueueDelayMs: Double = 0

    private var reportTimer: Timer?
    private var isRunning = false

    private(set) var livingAVPlayers: Int = 0
    private var livingAVPlayersByOwner: [AVPlayerOwner: Int] = [:]

    // os_signpost for Instruments integration
    nonisolated static let signpostLog = OSLog(subsystem: "com.masko.agent", category: "Perf")

    private init() {
        for event in Event.allCases { counters[event] = 0 }
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true

        for event in Event.allCases {
            counters[event] = 0
            previousCounters[event] = 0
            ratesPerSecond[event] = 0
            slowDurationsMs[event] = 0
            latestSlowDurationsMs[event] = 0
        }

        startStallDetection()
        startReportTimer()

        print("[PerfMonitor] Started")
    }

    // MARK: - Event Tracking

    nonisolated func track(_ event: Event) {
        // Fire-and-forget onto main actor — counter increment is cheap
        Task { @MainActor in
            self.counters[event, default: 0] += 1
        }
    }

    /// Track a block's duration and log if it exceeds a threshold.
    /// Returns the duration in milliseconds.
    @discardableResult
    nonisolated func measure(_ event: Event, threshold: Double = 16, _ block: () -> Void) -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        block()
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        recordMeasuredEvent(event, elapsed: elapsed, threshold: threshold)
        return elapsed
    }

    func recordDuration(_ event: Event, elapsed: Double, threshold: Double = 16) {
        if elapsed > threshold {
            os_signpost(.event, log: PerfMonitor.signpostLog, name: "slow_op",
                        "%{public}s took %.1fms", event.rawValue, elapsed)
            print("[PerfMonitor] SLOW: \(event.rawValue) took \(String(format: "%.1f", elapsed))ms (threshold: \(Int(threshold))ms)")
            slowDurationsMs[event] = max(slowDurationsMs[event, default: 0], elapsed)
        }
        counters[event, default: 0] += 1
    }

    private nonisolated func recordMeasuredEvent(_ event: Event, elapsed: Double, threshold: Double) {
        Task { @MainActor in
            self.recordDuration(event, elapsed: elapsed, threshold: threshold)
        }
    }

    // MARK: - AVPlayer Tracking

    func avPlayerCreated(owner: AVPlayerOwner = .other) {
        livingAVPlayers += 1
        livingAVPlayersByOwner[owner, default: 0] += 1
    }

    func avPlayerDestroyed(owner: AVPlayerOwner = .other) {
        livingAVPlayers = max(0, livingAVPlayers - 1)
        livingAVPlayersByOwner[owner] = max(0, livingAVPlayersByOwner[owner, default: 0] - 1)
    }

    // MARK: - Snapshot

    func snapshot() -> Snapshot {
        Snapshot(
            countsPerSecond: ratesPerSecond,
            slowDurationsMs: latestSlowDurationsMs,
            mainQueueDelayMs: worstMainQueueDelayMs,
            memoryMB: currentMemoryMB(),
            livingAVPlayers: livingAVPlayers,
            overlayAVPlayers: livingAVPlayersByOwner[.mascotPlayer, default: 0]
        )
    }

    // MARK: - Main Thread Stall Detection

    /// Runs a timer on a background queue that pings the main thread every 200ms.
    /// If the main thread doesn't respond within 250ms, we record a stall.
    private func startStallDetection() {
        let queue = DispatchQueue(label: "ai.masko.perfmonitor.stall", qos: .userInteractive)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(200))

        timer.setEventHandler { [weak self] in
            let pingTime = CFAbsoluteTimeGetCurrent()

            DispatchQueue.main.async {
                let responseTime = CFAbsoluteTimeGetCurrent()
                let stallMs = (responseTime - pingTime) * 1000

                Task { @MainActor in
                    guard let self, self.isRunning else { return }
                    if stallMs > self.worstMainQueueDelayMs {
                        self.worstMainQueueDelayMs = stallMs
                    }
                    if stallMs > 250 {
                        os_signpost(.event, log: PerfMonitor.signpostLog, name: "main_queue_delay",
                                    "Delay: %.0fms", stallMs)
                        print("[PerfMonitor] MAIN QUEUE DELAY: \(String(format: "%.0f", stallMs))ms")
                    }
                }
            }
        }
        timer.resume()
        stallDetectionTimer = timer
    }

    // MARK: - Periodic Report

    /// Every second, compute rates and optionally log warnings.
    private func startReportTimer() {
        reportTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.computeRates()
            }
        }
    }

    private func computeRates() {
        for event in Event.allCases {
            let current = counters[event, default: 0]
            let previous = previousCounters[event, default: 0]
            let rate = current - previous
            ratesPerSecond[event] = rate
            previousCounters[event] = current

            // Warn on hot paths
            switch event {
            case .setFrame where rate > 5:
                print("[PerfMonitor] WARNING: \(event.rawValue) at \(rate)/sec (target: <5)")
            case .savePosition where rate > 10:
                print("[PerfMonitor] WARNING: \(event.rawValue) at \(rate)/sec (target: <10)")
            case .motionReading where rate > 35,
                 .motionTiltInput where rate > 35:
                print("[PerfMonitor] WARNING: \(event.rawValue) at \(rate)/sec (target: <=35)")
            case .viewBodyStatsHUD, .viewBodyDebugHUD, .viewBodyStatsOverlay:
                if rate > 5 {
                    print("[PerfMonitor] WARNING: \(event.rawValue) at \(rate)/sec (target: <5)")
                }
            default: break
            }
        }
        latestSlowDurationsMs = slowDurationsMs
        for event in Event.allCases { slowDurationsMs[event] = 0 }

        // Reset worst stall for next window
        let mainQueueDelay = worstMainQueueDelayMs
        if mainQueueDelay > 100 {
            print("[PerfMonitor] Worst main queue delay this second: \(String(format: "%.0f", mainQueueDelay))ms")
        }
        worstMainQueueDelayMs = 0

        // Memory check
        let mem = currentMemoryMB()
        if mem > 500 {
            print("[PerfMonitor] WARNING: Memory at \(String(format: "%.0f", mem))MB (target: <500MB)")
        }

        // AVPlayer check. The overlay renderer is intentionally capped at two
        // players; AVPlayers of other owners are counted apart and
        // should not trigger the overlay warning.
        let overlayPlayers = livingAVPlayersByOwner[.mascotPlayer, default: 0]
        if overlayPlayers > 2 {
            print("[PerfMonitor] WARNING: \(overlayPlayers) overlay AVPlayers (target: <=2, total: \(livingAVPlayers))")
        }
    }

    // MARK: - Memory

    private func currentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / 1_048_576
    }
}

/// Nonisolated DEBUG helper for probes that run from plain classes or
/// background callbacks. It records back onto `PerfMonitor` on the main actor
/// without forcing the measured operation itself onto the main actor.
enum PerfProbe {
    static func track(_ event: PerfMonitor.Event) {
        Task { @MainActor in
            PerfMonitor.shared.recordDuration(event, elapsed: 0, threshold: .infinity)
        }
    }

    @discardableResult
    static func measure(_ event: PerfMonitor.Event, threshold: Double = 16, _ block: () -> Void) -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        block()
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        record(event, elapsed: elapsed, threshold: threshold)
        return elapsed
    }

    static func measureReturning<T>(
        _ event: PerfMonitor.Event,
        threshold: Double = 16,
        _ block: () -> T
    ) -> T {
        let start = CFAbsoluteTimeGetCurrent()
        let result = block()
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        record(event, elapsed: elapsed, threshold: threshold)
        return result
    }

    static func record(_ event: PerfMonitor.Event, elapsed: Double, threshold: Double = 16) {
        Task { @MainActor in
            PerfMonitor.shared.recordDuration(event, elapsed: elapsed, threshold: threshold)
        }
    }
}

enum DebugSwiftUIChanges {
    static let isEnabled = ProcessInfo.processInfo.environment["MASKO_VERBOSE_SWIFTUI_CHANGES"] == "1"
}
#endif
