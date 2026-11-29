import Foundation

/// Capped in-memory breadcrumbs for support reports.
///
/// Performance: sub-ms per hook, no timers, no filesystem or network I/O, and
/// at most 50 small metadata rows in memory. Does not store prompts, tool
/// inputs, commands, or hook payload bodies.
@MainActor
final class HookDiagnostics {
    struct Entry {
        let receivedAt: Date
        let stage: String
        let hookEventName: String?
        let source: String?
        let assistantClientKind: String?
        let sessionId: String?
        let route: String?
        let connectorId: String?
        let status: String
        let detail: String?
    }

    static let shared = HookDiagnostics()

    private var entries: [Entry] = []
    private let limit = 50
    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private init() {}

    func record(_ entry: Entry) {
        entries.insert(entry, at: 0)
        if entries.count > limit {
            entries.removeLast(entries.count - limit)
        }
    }

    func latestRealHook(matching matches: (Entry) -> Bool) -> Entry? {
        entries.first { entry in
            guard entry.stage == "local_server_decode",
                  entry.status == "decoded",
                  !isDoctorTest(sessionId: entry.sessionId),
                  matches(entry) else {
                return false
            }
            return true
        }
    }

    func realHookCount(matching matches: (Entry) -> Bool) -> Int {
        entries.filter { entry in
            entry.stage == "local_server_decode" &&
                entry.status == "decoded" &&
                !isDoctorTest(sessionId: entry.sessionId) &&
                matches(entry)
        }.count
    }

    func hasRoutedHook(sessionId: String, hookEventName: String? = nil) -> Bool {
        entries.contains { entry in
            entry.stage == "hook_router" &&
                entry.status == "routed" &&
                entry.sessionId == sessionId &&
                (hookEventName == nil || entry.hookEventName == hookEventName)
        }
    }

    func hasDecodedHook(sessionId: String, hookEventName: String? = nil) -> Bool {
        entries.contains { entry in
            entry.stage == "local_server_decode" &&
                entry.status == "decoded" &&
                entry.sessionId == sessionId &&
                (hookEventName == nil || entry.hookEventName == hookEventName)
        }
    }

    func recentPayload() -> [[String: Any]] {
        entries.map { entry in
            [
                "received_at": Self.formatter.string(from: entry.receivedAt),
                "stage": entry.stage,
                "hook_event_name": jsonValue(entry.hookEventName),
                "source": jsonValue(entry.source),
                "assistant_client_kind": jsonValue(entry.assistantClientKind),
                "session_id": jsonValue(entry.sessionId),
                "route": jsonValue(entry.route),
                "connector_id": jsonValue(entry.connectorId),
                "status": entry.status,
                "detail": jsonValue(entry.detail)
            ]
        }
    }

    func routingStatusCounts() -> [String: Int] {
        entries.reduce(into: [:]) { counts, entry in
            guard entry.stage == "hook_router" else { return }
            counts[entry.status, default: 0] += 1
        }
    }

    private func jsonValue(_ value: String?) -> Any {
        value ?? NSNull()
    }

    private func isDoctorTest(sessionId: String?) -> Bool {
        sessionId?.hasPrefix("doctor-test-") == true
    }
}
