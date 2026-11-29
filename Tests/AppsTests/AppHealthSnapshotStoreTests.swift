import Foundation
import XCTest
@testable import masko

@MainActor
final class AppHealthSnapshotStoreTests: XCTestCase {
    func testRefreshPublishesCheckingImmediatelyAndCompletesLater() async {
        let store = AppHealthSnapshotStore(probes: [
            DelayedHealthProbe(appId: "slow", delayNanoseconds: 30_000_000, status: .connected)
        ])

        store.refresh(appIds: ["slow"], reason: .installActionCompleted)

        XCTAssertEqual(store.snapshotsById["slow"]?.phase, .checking)
        XCTAssertEqual(store.snapshotsById["slow"]?.status, .ready)

        try? await Task.sleep(nanoseconds: 90_000_000)

        XCTAssertEqual(store.snapshotsById["slow"]?.phase, .succeeded)
        XCTAssertEqual(store.snapshotsById["slow"]?.status, .connected)
    }

    func testRefreshDoesNotWaitForSlowProbe() {
        let store = AppHealthSnapshotStore(probes: [
            DelayedHealthProbe(appId: "slow", delayNanoseconds: 500_000_000, status: .connected)
        ])

        let startedAt = Date()
        store.refresh(appIds: ["slow"], reason: .installActionCompleted)

        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 0.05)
        XCTAssertEqual(store.snapshotsById["slow"]?.phase, .checking)
    }

    func testProbeTimeoutPublishesTimedOutSnapshot() async {
        let store = AppHealthSnapshotStore(
            probes: [
                DelayedHealthProbe(appId: "slow", delayNanoseconds: 500_000_000, status: .connected)
            ],
            probeTimeout: 0.05
        )

        store.refresh(appIds: ["slow"], reason: .installActionCompleted)

        try? await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertEqual(store.snapshotsById["slow"]?.phase, .timedOut)
        XCTAssertEqual(store.snapshotsById["slow"]?.status, .ready)
    }

    /// The timeout must win over a probe that blocks its thread instead of
    /// awaiting. The check waits for the result instead of measuring wall
    /// time: other test suites share the main actor and can delay this
    /// test's own wake-ups by seconds.
    func testProbeTimeoutDoesNotWaitForNonCooperativeProbe() async {
        let store = AppHealthSnapshotStore(
            probes: [
                BlockingHealthProbe(appId: "blocked", sleepSeconds: 3, status: .connected)
            ],
            probeTimeout: 0.05
        )

        store.refresh(appIds: ["blocked"], reason: .installActionCompleted)

        let deadline = Date().addingTimeInterval(2.5)
        while store.snapshotsById["blocked"]?.phase == .checking, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertEqual(store.snapshotsById["blocked"]?.phase, .timedOut)
        XCTAssertEqual(store.snapshotsById["blocked"]?.status, .ready)
    }

    func testMissingProbeUsesStaticConnectedSnapshot() {
        let store = AppHealthSnapshotStore()

        store.refresh(appIds: ["water"], reason: .installActionCompleted)

        XCTAssertEqual(store.snapshotsById["water"]?.phase, .succeeded)
        XCTAssertEqual(store.snapshotsById["water"]?.status, .connected)
    }
}

private struct DelayedHealthProbe: AppHealthProbe {
    let appId: String
    let delayNanoseconds: UInt64
    let status: SystemAppOverviewStatus

    func snapshot(reason: AppHealthRefreshReason) async -> AppHealthSnapshot {
        let startedAt = Date()
        try? await Task.sleep(nanoseconds: delayNanoseconds)
        return AppHealthProbeResult.make(
            appId: appId,
            reason: reason,
            startedAt: startedAt,
            status: status,
            diagnostics: ["probe": "delayed"]
        )
    }
}

private struct BlockingHealthProbe: AppHealthProbe {
    let appId: String
    let sleepSeconds: TimeInterval
    let status: SystemAppOverviewStatus

    func snapshot(reason: AppHealthRefreshReason) async -> AppHealthSnapshot {
        let startedAt = Date()
        BlockingHealthProbe.blockCurrentThread(for: sleepSeconds)
        return AppHealthProbeResult.make(
            appId: appId,
            reason: reason,
            startedAt: startedAt,
            status: status,
            diagnostics: ["probe": "blocking"]
        )
    }

    private static func blockCurrentThread(for seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
