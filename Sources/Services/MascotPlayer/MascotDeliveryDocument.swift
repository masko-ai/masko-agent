import AVFoundation
import CryptoKit
import Foundation

/// A JSON value read without losing whether a number was written as an
/// integer, so a delivery handed back to the player keeps
/// `deliverySchemaVersion: 1` exactly as Masko sent it.
enum MascotJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([MascotJSONValue])
    case object([String: MascotJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([MascotJSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: MascotJSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// The same value as `JSONSerialization` objects.
    var foundationObject: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return value
        case .int(let value): return NSNumber(value: value)
        case .double(let value): return NSNumber(value: value)
        case .string(let value): return value
        case .array(let value): return value.map(\.foundationObject)
        case .object(let value): return value.mapValues(\.foundationObject)
        }
    }

    var jsonData: Data? {
        try? JSONSerialization.data(withJSONObject: foundationObject, options: [.withoutEscapingSlashes])
    }
}

/// What a media link in a delivery points to, so the cache downloads and
/// checks it the right way.
enum MascotMediaKind: String, Sendable, Hashable {
    case video
    case image
    case sound
}

struct MascotMediaFile: Sendable, Hashable {
    let url: URL
    let kind: MascotMediaKind
}

/// The Mac's own copy of one release delivery (the `delivery` object of the
/// mascot config routes), kept as JSON so every field the player reads
/// survives: clip voices, speed inputs, `release.id`. The Mac renames old
/// input names in it, lists its media and points every link at the local
/// cache before the player sees it.
///
/// Performance: built from a 50 to 300 KB JSON document once per mascot
/// launch, link refresh or release, on the main actor; a few milliseconds.
struct MascotDeliveryDocument {
    private(set) var root: [String: Any]

    init?(data: Data) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              root["runtimeGraph"] is [String: Any] else {
            return nil
        }
        self.root = root
    }

    init(root: [String: Any]) {
        self.root = root
    }

    var data: Data {
        (try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    var releaseId: String? {
        (root["release"] as? [String: Any])?["id"] as? String
    }

    /// Whether this delivery came from Masko or was built on this Mac from a
    /// saved config (`wrap`).
    var isWrapped: Bool {
        root[Self.wrappedMarker] as? Bool == true
    }

    private var graph: [String: Any] {
        get { root["runtimeGraph"] as? [String: Any] ?? [:] }
        set { root["runtimeGraph"] = newValue }
    }

    private var edges: [[String: Any]] {
        graph["edges"] as? [[String: Any]] ?? []
    }

    private var nodes: [[String: Any]] {
        graph["nodes"] as? [[String: Any]] ?? []
    }

    // MARK: - A delivery from a saved config

    /// Marks deliveries this Mac built from a config. The player ignores
    /// fields it does not know (rules.md 1.2).
    static let wrappedMarker = "maskoMacWrapped"

    /// A delivery built from a saved config: mascots installed before the Mac
    /// kept deliveries, dev installs from the canvas export, and an offline
    /// first launch after the update. It has no `release`, no clip voices and
    /// no speed inputs, because the config never kept them.
    static func wrapping(_ config: MaskoAnimationConfig) -> MascotDeliveryDocument {
        let graphData = (try? JSONEncoder().encode(config)) ?? Data()
        var graph = (try? JSONSerialization.jsonObject(with: graphData)) as? [String: Any] ?? [:]
        graph["runtimeGraphSchemaVersion"] = 1
        graph["target"] = "macos"
        var requires: [String] = []
        if config.edges.contains(where: { $0.source == "*" }) {
            requires.append("any-state")
        }
        if config.edges.contains(where: { $0.conditionGroups?.isEmpty == false }) {
            requires.append("condition-groups")
        }
        return MascotDeliveryDocument(root: [
            "deliverySchemaVersion": 1,
            "playerContract": 1,
            "requires": requires,
            "target": "macos",
            "mode": "selected",
            "runtimeGraph": graph,
            wrappedMarker: true
        ])
    }

    // MARK: - Old canvases

    /// Reads old canvases the way the Mac always has:
    /// - renames the old input names (`MascotConfigUpgrader`), plus
    ///   `interactive::clicked`, which the Mac set on a click and the player
    ///   calls `action::click`;
    /// - turns `node::nodeTime == N` into `>= N`. An exact time in a pose
    ///   meant "after N ms": the old engine met it at its timer tick, the
    ///   player never lands on the exact millisecond.
    ///
    /// The same rewrite runs on every refreshed delivery, or the player
    /// would see another graph and refuse its links.
    mutating func applyMacUpgrades() {
        var graph = self.graph
        if var edges = graph["edges"] as? [[String: Any]] {
            for index in edges.indices {
                if let conditions = edges[index]["conditions"] as? [[String: Any]] {
                    edges[index]["conditions"] = conditions.map(Self.upgradedCondition)
                }
                if let groups = edges[index]["conditionGroups"] as? [[[String: Any]]] {
                    edges[index]["conditionGroups"] = groups.map { $0.map(Self.upgradedCondition) }
                }
                if let speedInput = edges[index]["speedInput"] as? String {
                    edges[index]["speedInput"] = Self.playerInputName(for: speedInput)
                }
            }
            graph["edges"] = edges
        }
        if var inputs = graph["inputs"] as? [[String: Any]] {
            for index in inputs.indices {
                if let name = inputs[index]["name"] as? String {
                    inputs[index]["name"] = Self.playerInputName(for: name)
                }
            }
            graph["inputs"] = inputs
        }
        self.graph = graph
    }

    static func playerInputName(for name: String) -> String {
        if name == MascotRawInput.Interactive.clicked {
            return MascotPlayerInputNames.click
        }
        return MascotConfigUpgrader.inputName(for: name)
    }

    private static func upgradedCondition(_ condition: [String: Any]) -> [String: Any] {
        guard let input = condition["input"] as? String else { return condition }
        var condition = condition
        let name = playerInputName(for: input)
        condition["input"] = name
        // A missing `op` means "==" for both engines.
        if name == "node::nodeTime", (condition["op"] as? String ?? "==") == "==" {
            condition["op"] = ">="
        }
        return condition
    }

    // MARK: - What the graph reads

    /// Every name a condition reads. The Mac forwards a physics or motion
    /// fact only when the canvas reads it.
    var readInputNames: Set<String> {
        var names = Set<String>()
        for edge in edges {
            for condition in edge["conditions"] as? [[String: Any]] ?? [] {
                if let input = condition["input"] as? String { names.insert(input) }
            }
            for group in edge["conditionGroups"] as? [[[String: Any]]] ?? [] {
                for condition in group {
                    if let input = condition["input"] as? String { names.insert(input) }
                }
            }
        }
        return names
    }

    /// Number inputs that set a clip's speed (`speedInput`, rules.md 9.2).
    var speedInputNames: Set<String> {
        Set(edges.compactMap { $0["speedInput"] as? String })
    }

    var initialNode: String? {
        graph["initialNode"] as? String
    }

    // MARK: - Media

    /// Every file the delivery can play on the Mac: each edge's HEVC clips,
    /// each pose's still picture and each edge sound. The initial pose's
    /// clips come first, then its other moves and every pose clip, then the
    /// rest, then pictures and sounds, the order a new mascot needs them.
    var mediaFiles: [MascotMediaFile] {
        let initial = initialNode
        var first: [MascotMediaFile] = []
        var second: [MascotMediaFile] = []
        var third: [MascotMediaFile] = []
        var rest: [MascotMediaFile] = []
        for edge in edges {
            let source = edge["source"] as? String
            let isLoop = edge["isLoop"] as? Bool ?? false
            let clips = Self.videoLinks(in: edge["videos"]).map { MascotMediaFile(url: $0, kind: .video) }
            if source == initial && isLoop {
                first += clips
            } else if source == initial || isLoop {
                second += clips
            } else {
                third += clips
            }
            if let sound = edge["sound"] as? [String: Any],
               let link = (sound["url"] as? String).flatMap(Self.mediaURL) {
                rest.append(MascotMediaFile(url: link, kind: .sound))
            }
        }
        let stills = nodes.compactMap { node -> MascotMediaFile? in
            guard let link = (node["transparentThumbnailUrl"] as? String).flatMap(Self.mediaURL) else {
                return nil
            }
            return MascotMediaFile(url: link, kind: .image)
        }
        var seen = Set<String>()
        return (first + second + third + stills + rest).filter {
            seen.insert(VideoCache.cacheKey(for: $0.url)).inserted
        }
    }

    /// The clip files the Apple player reads: AV1 when the clip has one (a
    /// delivery asked with `formats=av1` carries it alone), else HEVC.
    static let playerVideoKeys = ["av1", "hevc"]

    /// Points every media link at `local(link, kind)`: AV1 and HEVC clips and
    /// their size variants, stills and sounds. WebM and stacked files are for
    /// other platforms; the Apple player never reads them, so they stay as given.
    mutating func localize(_ local: (URL, MascotMediaKind) -> URL) {
        var graph = self.graph
        if var edges = graph["edges"] as? [[String: Any]] {
            for index in edges.indices {
                if var videos = edges[index]["videos"] as? [String: Any] {
                    for key in Self.playerVideoKeys {
                        if let link = (videos[key] as? String).flatMap(Self.mediaURL) {
                            videos[key] = local(link, .video).absoluteString
                        }
                    }
                    if var variants = videos["variants"] as? [String: Any] {
                        for (size, value) in variants {
                            guard var files = value as? [String: Any] else { continue }
                            for key in Self.playerVideoKeys {
                                if let link = (files[key] as? String).flatMap(Self.mediaURL) {
                                    files[key] = local(link, .video).absoluteString
                                }
                            }
                            variants[size] = files
                        }
                        videos["variants"] = variants
                    }
                    edges[index]["videos"] = videos
                }
                if var sound = edges[index]["sound"] as? [String: Any],
                   let link = (sound["url"] as? String).flatMap(Self.mediaURL) {
                    sound["url"] = local(link, .sound).absoluteString
                    edges[index]["sound"] = sound
                }
            }
            graph["edges"] = edges
        }
        if var nodes = graph["nodes"] as? [[String: Any]] {
            for index in nodes.indices {
                if let link = (nodes[index]["transparentThumbnailUrl"] as? String).flatMap(Self.mediaURL) {
                    nodes[index]["transparentThumbnailUrl"] = local(link, .image).absoluteString
                }
            }
            graph["nodes"] = nodes
        }
        self.graph = graph
    }

    /// Takes away the signed-link lease, so the player never asks for fresh
    /// links of a release that is about to be replaced.
    mutating func removeDeliveryAccess() {
        root["deliveryAccess"] = nil
    }

    private static func videoLinks(in value: Any?) -> [URL] {
        guard let videos = value as? [String: Any] else { return [] }
        var links: [URL] = []
        links += playerVideoKeys.compactMap { (videos[$0] as? String).flatMap(mediaURL) }
        if let variants = videos["variants"] as? [String: Any] {
            for key in variants.keys.sorted() {
                guard let files = variants[key] as? [String: Any] else { continue }
                links += playerVideoKeys.compactMap { (files[$0] as? String).flatMap(mediaURL) }
            }
        }
        return links
    }

    private static func mediaURL(_ text: String) -> URL? {
        guard !text.isEmpty, let url = URL(string: text), url.scheme != nil else { return nil }
        return url
    }

    // MARK: - Same release

    /// `[release.id, runtimeGraph]` with every link blanked, as the player
    /// compares two deliveries (`Delivery.sameRelease`): equal shapes are
    /// the same release with other links.
    var shape: Data? {
        let release = (root["release"] as? [String: Any])?["id"] ?? NSNull()
        let graph = MascotDeliveryFingerprint.withoutLinks(root["runtimeGraph"] ?? NSNull())
        return try? JSONSerialization.data(withJSONObject: [release, graph], options: [.sortedKeys])
    }
}

/// Names the player gives the person (rules.md 3.5) and the Mac's own facts.
enum MascotPlayerInputNames {
    static let click = "action::click"
    static let pointerHover = "behavior::pointerHover"
    static let isGrounded = "physics::isGrounded"
}

/// Which saved config a stored delivery belongs to: the graph the config
/// plays, after the Mac's renames, with every link left out. A refreshed
/// link never changes it; a new release with another graph does.
enum MascotDeliveryFingerprint {
    static func of(_ config: MaskoAnimationConfig) -> String? {
        let upgraded = MascotConfigUpgrader.upgrade(config)
        guard let encoded = try? JSONEncoder().encode(upgraded),
              let object = try? JSONSerialization.jsonObject(with: encoded),
              let bytes = try? JSONSerialization.data(
                withJSONObject: withoutLinks(object),
                options: [.sortedKeys]
              ) else {
            return nil
        }
        return SHA256.hash(data: bytes).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func withoutLinks(_ value: Any) -> Any {
        switch value {
        case let text as String:
            let link = text.range(
                of: "^(https?|blob|data|file):",
                options: [.regularExpression, .caseInsensitive]
            )
            return link == nil ? text : ""
        case let values as [Any]:
            return values.map(withoutLinks)
        case let values as [String: Any]:
            return values.mapValues(withoutLinks)
        default:
            return value
        }
    }
}

// MARK: - Clip lengths

/// How long a clip lasts on screen, as the Mac has always played it. The old
/// engine stretched every clip without a `speed` to its listed `duration`
/// (rate = file length / duration, 1 within 1 %). The player plays a clip at
/// its `speed` and ends it `duration / rate + 1 s` after it shows. Writing
/// the file's real length as `duration`, and the old stretch as `speed`,
/// keeps today's on-screen length: the safety net never cuts, loop counts
/// and `node::nodeTime` keep their timing, and a move's `movement` seconds
/// match today's slide.
struct MascotClipTiming: Equatable, Sendable {
    let duration: Double
    /// Set only when the edge has no `speed` of its own and the file's
    /// length differs from the listed one by 1 % or more.
    let speed: Double?

    /// The timing that plays a clip of `real` seconds as the old engine
    /// did, or nil when the listed values already do.
    static func make(listed: Double, speed: Double?, real: Double) -> MascotClipTiming? {
        guard real.isFinite, real > 0 else { return nil }
        if speed != nil {
            // The canvas set the rate: keep it, and only make room for the
            // whole file before the safety net.
            return abs(real - listed) < 0.0005 ? nil : MascotClipTiming(duration: real, speed: nil)
        }
        guard listed > 0 else {
            // Today a clip listed at 0 s plays at rate 1, its whole file.
            return MascotClipTiming(duration: real, speed: nil)
        }
        let rate = real / listed
        if abs(rate - 1) < 0.01 {
            return abs(real - listed) < 0.0005 ? nil : MascotClipTiming(duration: real, speed: nil)
        }
        return MascotClipTiming(duration: real, speed: rate)
    }
}

extension MascotDeliveryDocument {
    /// Edges whose clip file is on this Mac, with its listed timing, keyed by
    /// the cache key of their clip file (AV1, else HEVC).
    var clipTimingCandidates: [(edgeId: String, file: URL, listed: Double, speed: Double?)] {
        (root["runtimeGraph"] as? [String: Any])?["edges"]
            .flatMap { $0 as? [[String: Any]] }?
            .compactMap { edge in
                guard let id = edge["id"] as? String,
                      let videos = edge["videos"] as? [String: Any],
                      let file = Self.playerVideoKeys.lazy
                        .compactMap({ (videos[$0] as? String).flatMap(URL.init(string:)) })
                        .first(where: { $0.scheme != nil })
                else { return nil }
                let listed = (edge["duration"] as? NSNumber)?.doubleValue ?? 0
                let speed = (edge["speed"] as? NSNumber)?.doubleValue
                return (id, file, listed, speed)
            } ?? []
    }

    /// Writes measured clip timings into the graph (`MascotClipTiming`).
    mutating func applyClipTimings(_ timings: [String: MascotClipTiming]) {
        guard !timings.isEmpty,
              var graph = root["runtimeGraph"] as? [String: Any],
              var edges = graph["edges"] as? [[String: Any]] else { return }
        for index in edges.indices {
            guard let id = edges[index]["id"] as? String, let timing = timings[id] else { continue }
            edges[index]["duration"] = timing.duration
            if let speed = timing.speed {
                edges[index]["speed"] = speed
            }
        }
        graph["edges"] = edges
        root["runtimeGraph"] = graph
    }
}

/// Real lengths of cached clip files, read once per file with AVFoundation
/// and kept in `clip-lengths.json` next to the cache, so a relaunch or a
/// wake from snooze never reads them again. A cache key names one file's
/// content (a new release has new file paths), so a length never changes.
///
/// Performance: one `AVURLAsset` duration load per new clip file (a few
/// milliseconds, a handful in parallel); one small JSON write per batch.
actor MascotClipLengths {
    static let shared = MascotClipLengths(
        store: VideoCache.shared.cacheDir.deletingLastPathComponent().appendingPathComponent("clip-lengths.json")
    )

    private let store: URL
    private var lengths: [String: Double]?

    init(store: URL) {
        self.store = store
    }

    /// The timings that keep today's on-screen length for every clip of the
    /// delivery whose file is cached.
    func timings(for document: MascotDeliveryDocument, cache: VideoCache) async -> [String: MascotClipTiming] {
        let candidates = document.clipTimingCandidates
        var known = loaded()
        let unknown = Set(candidates.map { VideoCache.cacheKey(for: $0.file) }).subtracting(known.keys)
        let files = candidates.filter { unknown.contains(VideoCache.cacheKey(for: $0.file)) }
            .map { cache.localFile(for: $0.file) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        if !files.isEmpty {
            let measured = await withTaskGroup(of: (String, Double?).self) { group in
                for file in Set(files) {
                    group.addTask { (file.lastPathComponent, await Self.length(of: file)) }
                }
                var found: [String: Double] = [:]
                for await (key, seconds) in group {
                    if let seconds { found[key] = seconds }
                }
                return found
            }
            known.merge(measured) { _, new in new }
            lengths = known
            save(known)
        }
        var timings: [String: MascotClipTiming] = [:]
        for candidate in candidates {
            guard let real = known[VideoCache.cacheKey(for: candidate.file)],
                  let timing = MascotClipTiming.make(listed: candidate.listed, speed: candidate.speed, real: real) else {
                continue
            }
            timings[candidate.edgeId] = timing
        }
        return timings
    }

    private func loaded() -> [String: Double] {
        if let lengths { return lengths }
        let read = (try? Data(contentsOf: store))
            .flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
        lengths = read
        return read
    }

    private func save(_ lengths: [String: Double]) {
        guard let data = try? JSONEncoder().encode(lengths) else { return }
        try? data.write(to: store, options: .atomic)
    }

    private static func length(of file: URL) async -> Double? {
        let asset = AVURLAsset(url: file)
        guard let duration = try? await asset.load(.duration),
              duration.isValid, duration.seconds.isFinite, duration.seconds > 0 else { return nil }
        return duration.seconds
    }
}
