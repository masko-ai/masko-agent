import Foundation

@MainActor
@Observable
final class AppHealthSnapshotStore {
    private let probesById: [String: any AppHealthProbe]
    private let probeTimeout: TimeInterval
    /// Waits out a probe's timeout. Tests replace it to fire timeouts on cue.
    private let waitForTimeout: @Sendable (TimeInterval) async -> Void
    private var tasksById: [String: Task<Void, Never>] = [:]
    private var generationsById: [String: Int] = [:]

    private(set) var snapshotsById: [String: AppHealthSnapshot] = [:]
    private(set) var revision = 0

    init(
        probes: [any AppHealthProbe] = [],
        probeTimeout: TimeInterval = 2.0,
        waitForTimeout: @escaping @Sendable (TimeInterval) async -> Void = { timeout in
            try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
        }
    ) {
        self.probesById = Dictionary(uniqueKeysWithValues: probes.map { ($0.appId, $0) })
        self.probeTimeout = probeTimeout
        self.waitForTimeout = waitForTimeout
    }

    func refresh(appIds: [String], reason: AppHealthRefreshReason) {
        for appId in Array(Set(appIds)).sorted() {
            guard let probe = probesById[appId] else {
                // Apps without a probe have nothing to check, so they count as connected.
                publish(AppHealthSnapshot.staticConnected(appId: appId, reason: reason))
                continue
            }
            start(probe: probe, reason: reason)
        }
    }

    private func start(probe: any AppHealthProbe, reason: AppHealthRefreshReason) {
        let appId = probe.appId
        let generation = (generationsById[appId] ?? 0) + 1
        generationsById[appId] = generation
        tasksById[appId]?.cancel()

        let previousStatus = snapshotsById[appId]?.status
        publish(.checking(appId: appId, previousStatus: previousStatus, reason: reason))

        let timeout = probeTimeout
        let waitForTimeout = waitForTimeout
        tasksById[appId] = Task(priority: .utility) { [weak self] in
            let snapshot = await Self.runProbe(
                probe,
                reason: reason,
                timeout: timeout,
                waitForTimeout: waitForTimeout,
                previousStatus: previousStatus
            )
            await MainActor.run {
                self?.complete(snapshot, generation: generation)
            }
        }
    }

    private nonisolated static func runProbe(
        _ probe: any AppHealthProbe,
        reason: AppHealthRefreshReason,
        timeout: TimeInterval,
        waitForTimeout: @escaping @Sendable (TimeInterval) async -> Void,
        previousStatus: SystemAppOverviewStatus?
    ) async -> AppHealthSnapshot {
        DiagnosticBreadcrumbs.mark("app_health.probe.begin", [
            "app_id": probe.appId,
            "reason": reason.rawValue,
        ])
        let race = AppHealthProbeRace()
        let probeTask = Task {
            await race.complete(await probe.snapshot(reason: reason))
        }
        let timeoutTask = Task {
            await waitForTimeout(timeout)
            guard !Task.isCancelled else { return }
            await race.complete(.timedOut(
                appId: probe.appId,
                previousStatus: previousStatus,
                timeout: timeout,
                reason: reason
            ))
        }
        let snapshot = await race.wait()
        probeTask.cancel()
        timeoutTask.cancel()
        DiagnosticBreadcrumbs.mark("app_health.probe.end", [
            "app_id": snapshot.appId,
            "duration_ms": Int((snapshot.duration ?? 0) * 1000),
            "phase": snapshot.phase.logValue,
            "reason": reason.rawValue,
            "status": String(describing: snapshot.status),
        ])
        return snapshot
    }

    private func complete(_ snapshot: AppHealthSnapshot, generation: Int) {
        guard generationsById[snapshot.appId] == generation else {
            DiagnosticBreadcrumbs.mark("app_health.probe.stale_result", [
                "app_id": snapshot.appId,
                "phase": snapshot.phase.logValue,
            ])
            return
        }
        tasksById[snapshot.appId] = nil
        publish(snapshot)
    }

    private func publish(_ snapshot: AppHealthSnapshot) {
        guard snapshotsById[snapshot.appId] != snapshot else { return }
        snapshotsById[snapshot.appId] = snapshot
        revision += 1
    }
}

private actor AppHealthProbeRace {
    private var snapshot: AppHealthSnapshot?
    private var continuation: CheckedContinuation<AppHealthSnapshot, Never>?

    func wait() async -> AppHealthSnapshot {
        if let snapshot { return snapshot }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func complete(_ snapshot: AppHealthSnapshot) {
        guard self.snapshot == nil else { return }
        self.snapshot = snapshot
        continuation?.resume(returning: snapshot)
        continuation = nil
    }
}
