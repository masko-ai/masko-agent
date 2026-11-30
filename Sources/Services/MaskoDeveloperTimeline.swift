import Foundation

enum MaskoTimelineLevel: String, Sendable {
    case core
    case detail
    case diagnostic
}

enum MaskoTimelineOutcome: String, Sendable, Equatable {
    case success
    case ignored
    case failure
    case rejected
    case cancelled
    case timeout
}

/// A validated canonical event name. Event names are lowercase dot-separated
/// words so every producer contributes to one queryable vocabulary.
struct MaskoTimelineEventName: RawRepresentable, Hashable, Sendable {
    let rawValue: String

    init?(rawValue: String) {
        let parts = rawValue.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2,
              parts.allSatisfy({ part in
                  !part.isEmpty && part.allSatisfy { character in
                      character.isLowercase || character.isNumber || character == "_"
                  }
              }) else { return nil }
        self.rawValue = rawValue
    }

    private init(canonical rawValue: String) {
        self.rawValue = rawValue
    }

    static let runtimeStarted = Self(canonical: "runtime.started")
    static let runtimeReady = Self(canonical: "runtime.ready")
    static let runtimeStopping = Self(canonical: "runtime.stopping")
    static let appLifecycleChanged = Self(canonical: "app.lifecycle.changed")
    static let appCallbackStarted = Self(canonical: "app.callback.started")
    static let appCallbackCompleted = Self(canonical: "app.callback.completed")
    static let appCallbackFailed = Self(canonical: "app.callback.failed")
    static let surfaceProjectionSelectionChanged = Self(canonical: "surface.projection.selection.changed")
    static let arbitrationVerdictChanged = Self(canonical: "arbitration.verdict.changed")
    static let commandReceived = Self(canonical: "command.received")
    static let commandRouted = Self(canonical: "command.routed")
    static let commandHandled = Self(canonical: "command.handled")
    static let commandUnhandled = Self(canonical: "command.unhandled")
    static let commandPassedThrough = Self(canonical: "command.passed_through")
    static let mascotInputPublished = Self(canonical: "mascot.input.published")
    static let mascotRequestAccepted = Self(canonical: "mascot.request.accepted")
    static let mascotArbitrationVerdictChanged = Self(canonical: "mascot.arbitration.verdict.changed")
    static let canvasInputChanged = Self(canonical: "canvas.input.changed")
    static let mascotAnimationEvent = Self(canonical: "mascot.animation.event")
    static let mascotPhysicsEvent = Self(canonical: "mascot.physics.event")
    static let mascotInteractionEvent = Self(canonical: "mascot.interaction.event")
    static let mascotPlacementAnchorChanged = Self(canonical: "mascot.placement_anchor.changed")
    static let mascotOverlayLifecycleEvent = Self(canonical: "mascot.overlay.lifecycle.event")
    static let mediaLoaderVisibilityChanged = Self(canonical: "media.loader.visibility.changed")
    static let mediaPreparationEvent = Self(canonical: "media.preparation.event")
    static let videoCacheEvent = Self(canonical: "video.cache.event")
}

enum MaskoTimelineValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case strings([String])
    case array([MaskoTimelineValue])
    case object([String: MaskoTimelineValue])

    fileprivate var jsonObject: Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let value):
            return value
        case .int(let value):
            return value
        case .double(let value):
            return value
        case .string(let value):
            return value
        case .strings(let values):
            return values
        case .array(let values):
            return values.map(\.jsonObject)
        case .object(let values):
            return values.mapValues(\.jsonObject)
        }
    }

    static func jsonSafe(_ value: Any) -> MaskoTimelineValue? {
        switch value {
        case is NSNull:
            return .null
        case let value as Bool:
            return .bool(value)
        case let value as Int:
            return .int(value)
        case let value as Double where value.isFinite:
            return .double(value)
        case let value as Float where value.isFinite:
            return .double(Double(value))
        case let value as CGFloat where value.isFinite:
            return .double(Double(value))
        case let value as String:
            return .string(value)
        case let values as [String]:
            return .strings(values)
        case let values as [Any]:
            return .array(values.compactMap(jsonSafe))
        case let values as [String: Any]:
            return .object(values.compactMapValues(jsonSafe))
        default:
            return nil
        }
    }
}

struct MaskoTimelineContext: Sendable {
    let traceId: String?
    let parentEventId: String?
    let operationId: String?

    init(
        traceId: String? = nil,
        parentEventId: String? = nil,
        operationId: String? = nil
    ) {
        self.traceId = traceId
        self.parentEventId = parentEventId
        self.operationId = operationId
    }
}

/// Inherits one causal operation across synchronous work and child tasks.
/// Runtime owners establish the scope at real boundaries, such as an app
/// callback. Domain APIs do not carry diagnostic parameters.
enum MaskoTimelineScope {
    @TaskLocal static var context: MaskoTimelineContext?

    static func withValue<Result>(
        _ context: MaskoTimelineContext,
        operation: () throws -> Result
    ) rethrows -> Result {
        try $context.withValue(context, operation: operation)
    }

    static func withValue<Result>(
        _ context: MaskoTimelineContext,
        operation: () async throws -> Result
    ) async rethrows -> Result {
        try await $context.withValue(context, operation: operation)
    }
}

struct MaskoTimelineEmission: Equatable, Sendable {
    let eventId: String
    let traceId: String
}

/// The only durable writer for Masko's local causal developer timeline.
/// Domain owners provide safe typed details; this writer owns ordering,
/// identifiers, redaction, rotation, and serialization.
final class MaskoDeveloperTimeline: @unchecked Sendable {
    struct Configuration {
        var enabled: Bool
        var printsToStandardOutput: Bool
        var recordsDiagnosticEvents: Bool
        var directory: URL
        var fileURL: URL?
        var maxFileBytes: UInt64
        var maxRotatedFiles: Int
        var retentionDays: Int
        var now: () -> Date
        var uptime: () -> TimeInterval
        var makeID: () -> String

        init(
            enabled: Bool,
            printsToStandardOutput: Bool = false,
            recordsDiagnosticEvents: Bool = true,
            directory: URL,
            fileURL: URL? = nil,
            maxFileBytes: UInt64 = 10 * 1_024 * 1_024,
            maxRotatedFiles: Int = 3,
            retentionDays: Int = 7,
            now: @escaping () -> Date = Date.init,
            uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
            makeID: @escaping () -> String = { UUID().uuidString }
        ) {
            self.enabled = enabled
            self.printsToStandardOutput = printsToStandardOutput
            self.recordsDiagnosticEvents = recordsDiagnosticEvents
            self.directory = directory
            self.fileURL = fileURL
            self.maxFileBytes = maxFileBytes
            self.maxRotatedFiles = max(0, maxRotatedFiles)
            self.retentionDays = max(1, retentionDays)
            self.now = now
            self.uptime = uptime
            self.makeID = makeID
        }

        static var runtimeDefault: Self {
            #if DEBUG
            let enabled = NSClassFromString("XCTest") == nil
                && ProcessInfo.processInfo.environment["MASKO_DEVELOPER_TIMELINE"] != "0"
            #else
            let enabled = false
            #endif
            return Self(
                enabled: enabled,
                printsToStandardOutput: ProcessInfo.processInfo.environment["MASKO_DEVELOPER_TIMELINE_STDOUT"] == "1",
                recordsDiagnosticEvents: ProcessInfo.processInfo.environment["MASKO_DEVELOPER_TIMELINE_DIAGNOSTIC"] == "1",
                directory: LocalStorage.appSupportDir
            )
        }
    }

    private static let runtimeShared = MaskoDeveloperTimeline(configuration: .runtimeDefault)
    @TaskLocal private static var scopedWriter: MaskoDeveloperTimeline?

    static var shared: MaskoDeveloperTimeline { scopedWriter ?? runtimeShared }

    /// Replaces the process writer only for the current task tree. Production
    /// code keeps using `shared`; tests can observe real producers without
    /// threading a diagnostic dependency through domain interfaces.
    static func withWriter<Result>(
        _ writer: MaskoDeveloperTimeline,
        operation: () throws -> Result
    ) rethrows -> Result {
        try $scopedWriter.withValue(writer, operation: operation)
    }

    static func withWriter<Result>(
        _ writer: MaskoDeveloperTimeline,
        operation: () async throws -> Result
    ) async rethrows -> Result {
        try await $scopedWriter.withValue(writer, operation: operation)
    }

    let runId: String
    private let configuration: Configuration
    private let queue = DispatchQueue(label: "com.masko.agent.developer-timeline", qos: .utility)
    private let originUptime: TimeInterval
    private var sequence = 0
    private var didPrune = false
    private var dayFile: (day: Int, url: URL)?

    init(configuration: Configuration) {
        self.configuration = configuration
        self.runId = configuration.makeID()
        self.originUptime = configuration.uptime()
    }

    func records(_ level: MaskoTimelineLevel) -> Bool {
        configuration.enabled
            && (level != .diagnostic || configuration.recordsDiagnosticEvents)
    }

    @discardableResult
    func emit(
        _ event: MaskoTimelineEventName,
        source: String,
        context explicitContext: MaskoTimelineContext? = nil,
        level: MaskoTimelineLevel = .core,
        outcome: MaskoTimelineOutcome? = .success,
        reason: String? = nil,
        appId: String? = nil,
        surfaceId: String? = nil,
        surfaceInstanceId: String? = nil,
        surfacePresentationId: String? = nil,
        mascotId: String? = nil,
        requestId: String? = nil,
        playbackId: String? = nil,
        from: String? = nil,
        to: String? = nil,
        durationMilliseconds: Int? = nil,
        timestamp: Date? = nil,
        details: [String: MaskoTimelineValue] = [:]
    ) -> MaskoTimelineEmission {
        let context = explicitContext
            ?? MaskoTimelineScope.context
            ?? MaskoTimelineContext()
        // Release builds disable the timeline. Skip the two UUIDs per call
        // there; the emission only seeds child contexts, which are disabled
        // too. When enabled, IDs are still made for unrecorded levels so a
        // recorded child keeps a real trace.
        guard configuration.enabled else {
            return MaskoTimelineEmission(eventId: "", traceId: context.traceId ?? "")
        }
        let eventId = configuration.makeID()
        let traceId = context.traceId ?? configuration.makeID()
        let emission = MaskoTimelineEmission(eventId: eventId, traceId: traceId)
        guard records(level) else {
            return emission
        }

        queue.async { [self] in
            let eventTimestamp = timestamp ?? configuration.now()
            sequence += 1
            var row: [String: Any] = [
                "schema_version": 1,
                "ts": Self.iso8601(eventTimestamp),
                "monotonic_ms": max(0, Int((configuration.uptime() - originUptime) * 1_000)),
                "seq": sequence,
                "run_id": runId,
                "event_id": eventId,
                "trace_id": traceId,
                "level": level.rawValue,
                "event": event.rawValue,
                "source": source,
                "details": Self.sanitized(details).mapValues(\.jsonObject)
            ]
            Self.assign(context.parentEventId, to: "parent_event_id", in: &row)
            Self.assign(context.operationId, to: "operation_id", in: &row)
            Self.assign(outcome?.rawValue, to: "outcome", in: &row)
            Self.assign(reason, to: "reason", in: &row)
            Self.assign(appId, to: "app_id", in: &row)
            Self.assign(surfaceId, to: "surface_id", in: &row)
            Self.assign(surfaceInstanceId, to: "surface_instance_id", in: &row)
            Self.assign(surfacePresentationId, to: "surface_presentation_id", in: &row)
            Self.assign(mascotId, to: "mascot_id", in: &row)
            Self.assign(requestId, to: "request_id", in: &row)
            Self.assign(playbackId, to: "playback_id", in: &row)
            Self.assign(from, to: "from", in: &row)
            Self.assign(to, to: "to", in: &row)
            if let durationMilliseconds { row["duration_ms"] = durationMilliseconds }
            write(row, at: eventTimestamp)
        }
        return emission
    }

    /// Waits for all previously submitted events. Used by tests and clean
    /// shutdown paths, never from the writer queue itself.
    func flush() {
        guard configuration.enabled else { return }
        queue.sync {}
    }

    /// Converts existing JSON-safe diagnostic fields into the timeline's typed
    /// value model. New lifecycle code should prefer typed values at the call
    /// site; this conversion exists for high-volume diagnostic producers.
    static func details(_ fields: [String: Any]) -> [String: MaskoTimelineValue] {
        fields.compactMapValues(MaskoTimelineValue.jsonSafe)
    }

    private func write(_ row: [String: Any], at timestamp: Date) {
        guard JSONSerialization.isValidJSONObject(row),
              var payload = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else {
            return
        }
        payload.append(0x0A)
        if configuration.printsToStandardOutput,
           let line = String(data: payload.dropLast(), encoding: .utf8) {
            print("[MaskoDeveloperTimeline] \(line)")
        }
        let destination = fileURL(at: timestamp)
        if !didPrune {
            didPrune = true
            DiagnosticFile.prune(
                in: configuration.directory,
                prefix: "timeline-",
                retentionDays: configuration.retentionDays,
                now: timestamp
            )
        }
        DiagnosticFile.append(
            payload,
            to: destination,
            maxBytes: configuration.maxFileBytes,
            rotatedCopies: configuration.maxRotatedFiles
        )
    }

    /// Performance: one formatter for the process and one URL per day. A new
    /// `DateFormatter` per row was most of the writer's CPU.
    private func fileURL(at date: Date) -> URL {
        if let fileURL = configuration.fileURL { return fileURL }
        let day = Int((date.timeIntervalSince1970 / 86_400).rounded(.down))
        if let dayFile, dayFile.day == day { return dayFile.url }
        let url = configuration.directory
            .appendingPathComponent("timeline-\(Self.dayFormatter.string(from: date)).jsonl")
        dayFile = (day, url)
        return url
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd"
        return formatter
    }()

    private static func sanitized(
        _ details: [String: MaskoTimelineValue]
    ) -> [String: MaskoTimelineValue] {
        details.mapValuesWithKeys { key, value in
            isSensitive(key) ? .string("[redacted]") : sanitizeNested(value)
        }
    }

    private static func sanitizeNested(_ value: MaskoTimelineValue) -> MaskoTimelineValue {
        switch value {
        case .object(let object):
            return .object(object.mapValuesWithKeys { key, nested in
                isSensitive(key) ? .string("[redacted]") : sanitizeNested(nested)
            })
        case .array(let values):
            return .array(values.map(sanitizeNested))
        default:
            return value
        }
    }

    /// Built once: a new set per detail key was about 7% of the writer's time.
    private static let sensitiveKeys: Set<String> = [
        "authorization", "body", "clipboard", "cookie",
        "input", "password", "prompt", "request_body", "response_body",
        "secret", "shell_command", "text_input", "tool_input",
        "tool_response", "url"
    ]

    private static func isSensitive(_ key: String) -> Bool {
        let normalized = key.lowercased()
        return sensitiveKeys.contains(normalized)
            || normalized.contains("token")
            || normalized.contains("password")
            || normalized.contains("secret")
            || normalized.hasSuffix("path")
            || normalized.hasSuffix("url")
    }

    private static func assign(_ value: String?, to key: String, in row: inout [String: Any]) {
        if let value { row[key] = value }
    }

    private static func iso8601(_ date: Date) -> String {
        iso8601Formatter.string(from: date)
    }

    private static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

private extension Dictionary where Key == String, Value == MaskoTimelineValue {
    func mapValuesWithKeys(
        _ transform: (_ key: String, _ value: MaskoTimelineValue) -> MaskoTimelineValue
    ) -> [String: MaskoTimelineValue] {
        Dictionary(uniqueKeysWithValues: map { key, value in
            (key, transform(key, value))
        })
    }
}
