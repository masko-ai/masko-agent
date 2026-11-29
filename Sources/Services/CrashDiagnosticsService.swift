import Foundation

final class CrashDiagnosticsService {
    static let shared = CrashDiagnosticsService()

    private let defaults = UserDefaults.app
    private let prefix = "crash_diagnostics."
    private let crashTestEndpointEnabledKey = "crash_test_endpoint_enabled"
    private var heartbeatTimer: Timer?

    private init() {}

    func startCurrentRun(sessionId: String, now: Date = Date()) {
        let previous = previousRunSnapshot()
        if previous.wasUnclean {
            AnalyticsService.shared.track(.uncleanPreviousExit, properties: previous.analyticsProperties)
        }

        defaults.set(UUID().uuidString, forKey: key("run_id"))
        defaults.set(sessionId, forKey: key("session_id"))
        defaults.set(now, forKey: key("started_at"))
        defaults.set(now, forKey: key("last_seen_at"))
        defaults.set(false, forKey: key("clean_exit"))
        defaults.set(appVersion, forKey: key("app_version"))
        defaults.set(buildNumber, forKey: key("build_number"))
        defaults.synchronize()

        startHeartbeat()
    }

    func markCleanExit(now: Date = Date()) {
        defaults.set(now, forKey: key("last_seen_at"))
        defaults.set(now, forKey: key("ended_at"))
        defaults.set(true, forKey: key("clean_exit"))
        defaults.synchronize()
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    func triggerPostHogTestCrash(trigger: String = "settings_developer_button") {
        AnalyticsService.shared.track(.postHogCrashTestRequested, properties: [
            "session_id": AnalyticsService.shared.sessionId,
            "trigger": trigger,
        ])
        AnalyticsService.shared.flush()

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            fatalError("Masko debug test crash for PostHog error tracking")
        }
    }

    var isCrashTestEndpointEnabled: Bool {
        #if DEBUG
        true
        #else
        defaults.bool(forKey: crashTestEndpointEnabledKey)
        #endif
    }

    private func startHeartbeat() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.heartbeatTimer == nil else { return }
            self.heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.defaults.set(Date(), forKey: self.key("last_seen_at"))
            }
        }
    }

    private func previousRunSnapshot() -> PreviousRunSnapshot {
        let sessionId = defaults.string(forKey: key("session_id"))
        let runId = defaults.string(forKey: key("run_id"))
        let startedAt = defaults.object(forKey: key("started_at")) as? Date
        let lastSeenAt = defaults.object(forKey: key("last_seen_at")) as? Date
        let cleanExit = defaults.object(forKey: key("clean_exit")) as? Bool
        let previousAppVersion = defaults.string(forKey: key("app_version"))
        let previousBuildNumber = defaults.string(forKey: key("build_number"))

        return PreviousRunSnapshot(
            runId: runId,
            sessionId: sessionId,
            startedAt: startedAt,
            lastSeenAt: lastSeenAt,
            cleanExit: cleanExit,
            appVersion: previousAppVersion,
            buildNumber: previousBuildNumber
        )
    }

    private func key(_ suffix: String) -> String {
        prefix + suffix
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
    }

    private struct PreviousRunSnapshot {
        let runId: String?
        let sessionId: String?
        let startedAt: Date?
        let lastSeenAt: Date?
        let cleanExit: Bool?
        let appVersion: String?
        let buildNumber: String?

        var wasUnclean: Bool {
            runId != nil && cleanExit == false
        }

        var analyticsProperties: [String: Any] {
            var properties: [String: Any] = [
                "previous_clean_exit": cleanExit ?? false,
            ]
            if let runId {
                properties["previous_run_id"] = runId
            }
            if let sessionId {
                properties["previous_session_id"] = sessionId
            }
            if let startedAt {
                properties["previous_started_at"] = ISO8601DateFormatter().string(from: startedAt)
            }
            if let lastSeenAt {
                properties["previous_last_seen_at"] = ISO8601DateFormatter().string(from: lastSeenAt)
            }
            if let startedAt, let lastSeenAt {
                properties["seconds_between_start_and_last_seen"] = Int(max(0, lastSeenAt.timeIntervalSince(startedAt)))
            }
            if let appVersion {
                properties["previous_app_version"] = appVersion
            }
            if let buildNumber {
                properties["previous_build_number"] = buildNumber
            }
            return properties
        }
    }
}
