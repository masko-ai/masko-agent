import Foundation

enum AppHealthPhase: Equatable, Sendable {
    case checking
    case succeeded
    case failed
    case timedOut

    var logValue: String {
        switch self {
        case .checking: return "checking"
        case .succeeded: return "succeeded"
        case .failed: return "failed"
        case .timedOut: return "timed_out"
        }
    }
}

/// Why a health check ran. The menu bar repair and agent toggles are the only
/// callers left, so there is a single reason; it still shows in the debug state.
enum AppHealthRefreshReason: String, Sendable {
    case installActionCompleted
}

struct AppHealthSnapshot: Equatable, Sendable {
    let appId: String
    let status: SystemAppOverviewStatus
    let phase: AppHealthPhase
    let checkedAt: Date?
    let duration: TimeInterval?
    let reason: AppHealthRefreshReason?
    let diagnostics: [String: String]

    static func checking(
        appId: String,
        previousStatus: SystemAppOverviewStatus?,
        reason: AppHealthRefreshReason
    ) -> AppHealthSnapshot {
        AppHealthSnapshot(
            appId: appId,
            status: previousStatus ?? .ready,
            phase: .checking,
            checkedAt: nil,
            duration: nil,
            reason: reason,
            diagnostics: ["state": "probe_in_flight"]
        )
    }

    static func staticConnected(
        appId: String,
        reason: AppHealthRefreshReason?
    ) -> AppHealthSnapshot {
        AppHealthSnapshot(
            appId: appId,
            status: .connected,
            phase: .succeeded,
            checkedAt: Date(),
            duration: 0,
            reason: reason,
            diagnostics: ["probe": "static"]
        )
    }

    static func timedOut(
        appId: String,
        previousStatus: SystemAppOverviewStatus?,
        timeout: TimeInterval,
        reason: AppHealthRefreshReason
    ) -> AppHealthSnapshot {
        AppHealthSnapshot(
            appId: appId,
            status: previousStatus ?? .ready,
            phase: .timedOut,
            checkedAt: Date(),
            duration: timeout,
            reason: reason,
            diagnostics: ["timeout_seconds": String(format: "%.2f", timeout)]
        )
    }
}
