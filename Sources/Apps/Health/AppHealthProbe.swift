import Foundation

protocol AppHealthProbe: Sendable {
    var appId: String { get }
    func snapshot(reason: AppHealthRefreshReason) async -> AppHealthSnapshot
}

enum AppHealthProbeResult {
    static func make(
        appId: String,
        reason: AppHealthRefreshReason,
        startedAt: Date,
        status: SystemAppOverviewStatus,
        diagnostics: [String: String] = [:]
    ) -> AppHealthSnapshot {
        AppHealthSnapshot(
            appId: appId,
            status: status,
            phase: .succeeded,
            checkedAt: Date(),
            duration: Date().timeIntervalSince(startedAt),
            reason: reason,
            diagnostics: diagnostics
        )
    }
}
