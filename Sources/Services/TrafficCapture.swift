import Foundation

/// Captures every HTTP request/response and selected runtime diagnostics to a
/// JSONL file under `~/Library/Application Support/masko-agent/`.
///
/// **Explicitly opt-in in DEBUG builds** with `MASKO_TRAFFIC_CAPTURE=1`.
/// Release builds compile the enabled check to a constant `false`.
///
/// # Output file
///
/// One file per calendar day:
/// `traffic-YYYYMMDD.jsonl`
///
/// Each line is a single JSON object with:
/// ```
/// {
///   "ts": "2026-04-20T18:32:11.422Z",
///   "dir": "in" | "out" | "bus",
///   "channel": "/hook" | "/v1/hermes/events" | "bus.agent-event-diagnostic" | "bus.interact" | ...,
///   "source": "claude-code" | "gmail" | ... (optional),
///   "body": { ... raw JSON if parseable } | "...raw text..."
/// }
/// ```
///
/// Each app launch writes one `"session_start"` header line with the
/// Masko Agent version and the detected versions of the AI coding
/// tools found on the system — so every session log is self-describing.
///
/// # Usage in tests
///
/// Tests that touch the HTTP layer or the bus do NOT need to mock this
/// out: the file writer is lazily opened and errors are swallowed. In
/// release builds the whole thing compiles out.
///
/// # Privacy
///
/// This is DEBUG-only and explicit opt-in. If the captured file is ever shared
/// for support, the operator has full visibility of what is being sent. The
/// JSONL can contain tool input such as file paths, shell commands, or prompts.
enum TrafficCapture {

    #if DEBUG
    /// Raw traffic can contain prompts, commands, and paths, so a debug build
    /// alone is not consent to capture it.
    static let isEnabled: Bool = NSClassFromString("XCTest") == nil
        && ProcessInfo.processInfo.environment["MASKO_TRAFFIC_CAPTURE"] == "1"
    #else
    static let isEnabled = false
    #endif

    // MARK: - Public API

    /// Repairs permissions and enforces retention even when raw capture is off.
    /// Capture consent controls writes, not maintenance of existing sensitive
    /// files from an earlier opted-in session.
    static func prepareStorage() {
        writeQueue.async {
            performMaintenanceIfNeeded(now: Date())
        }
    }

    /// Inbound HTTP request.
    static func logInbound(route: String, body: Data) {
        guard isEnabled else { return }
        enqueue(Entry(dir: .in, channel: route, body: jsonOrText(body)))
    }

    /// Outbound HTTP response.
    static func logOutbound(route: String, status: String, body: String) {
        guard isEnabled else { return }
        let statusChannel = "\(route) → \(status)"
        enqueue(Entry(dir: .out, channel: statusChannel, body: .text(body)))
    }

    /// A diagnostic or interaction event on the in-process EventBus.
    static func logBus(kind: String, event: [String: Any]) {
        guard isEnabled else { return }
        enqueue(Entry(
            dir: .bus,
            channel: "bus.\(kind)",
            body: .object(event)
        ))
    }

    /// Write the header line for this process launch: Masko Agent
    /// version, OS version, detected AI tool versions. Call once from
    /// `AppStore.start()` (guarded by `#if DEBUG`).
    static func logSessionStart() {
        guard isEnabled else { return }
        let info = Bundle.main.infoDictionary ?? [:]
        let appVersion = info["CFBundleShortVersionString"] as? String ?? "unknown"
        let buildNumber = info["CFBundleVersion"] as? String ?? "unknown"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString

        let tools = ToolVersionProbe.detectAll()

        var header: [String: Any] = [
            "masko_desktop": "\(appVersion) (\(buildNumber))",
            "os": osVersion,
            "tools": tools.mapValues { $0 as Any }
        ]
        header["pid"] = ProcessInfo.processInfo.processIdentifier

        enqueue(Entry(
            dir: .session,
            channel: "session_start",
            body: .object(header)
        ))
    }

    // MARK: - Entry

    private enum Direction: String, Encodable {
        case `in` = "in"
        case out = "out"
        case bus = "bus"
        case session = "session"
    }

    private enum Body {
        case object([String: Any])
        case text(String)
        case json(Any)
    }

    private struct Entry {
        let dir: Direction
        let channel: String
        let source: String?
        let body: Body

        init(dir: Direction, channel: String, source: String? = nil, body: Body) {
            self.dir = dir
            self.channel = channel
            self.source = source
            self.body = body
        }
    }

    // MARK: - Writer (serial queue, append-only)

    private static let writeQueue = DispatchQueue(label: "com.masko.agent.traffic-capture", qos: .utility)
    private static let maxFileBytes: UInt64 = 10 * 1_024 * 1_024
    private static let maxRotatedFiles = 3
    private static let retentionDays = 2
    private static var didMaintain = false

    private static func enqueue(_ entry: Entry) {
        writeQueue.async {
            write(entry)
        }
    }

    private static func write(_ entry: Entry) {
        guard let url = dailyFileURL() else { return }
        performMaintenanceIfNeeded(now: Date())

        var line: [String: Any] = [
            "ts": iso8601Now(),
            "dir": entry.dir.rawValue,
            "channel": entry.channel
        ]
        if let source = entry.source { line["source"] = source }

        switch entry.body {
        case .object(let obj):
            line["body"] = obj
        case .text(let txt):
            line["body"] = txt
        case .json(let any):
            line["body"] = any
        }

        guard let data = try? JSONSerialization.data(
            withJSONObject: line,
            options: [.sortedKeys]
        ) else { return }

        var payload = data
        payload.append(0x0A) // newline

        DiagnosticFile.append(payload, to: url, maxBytes: maxFileBytes, rotatedCopies: maxRotatedFiles)
    }

    private static func performMaintenanceIfNeeded(now: Date) {
        guard !didMaintain else { return }
        didMaintain = true
        DiagnosticFile.prune(
            in: LocalStorage.appSupportDir,
            prefix: "traffic-",
            retentionDays: retentionDays,
            now: now
        )
    }

    // MARK: - Helpers

    private static func dailyFileURL() -> URL? {
        let dir = LocalStorage.appSupportDir
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        let stamp = formatter.string(from: Date())
        return dir.appendingPathComponent("traffic-\(stamp).jsonl")
    }

    private static func iso8601Now() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }

    /// Try to JSON-parse `data`; fall back to a raw UTF-8 preview.
    private static func jsonOrText(_ data: Data) -> Body {
        if let obj = try? JSONSerialization.jsonObject(with: data) {
            return .json(obj)
        }
        let preview = String(data: data.prefix(4096), encoding: .utf8) ?? "<binary \(data.count)B>"
        return .text(preview)
    }
}
