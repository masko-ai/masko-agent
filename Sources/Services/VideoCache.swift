import AVFoundation
import ImageIO
import CryptoKit
import Foundation

/// Pre-downloads and caches HEVC video files for instant local playback.
/// Cache keys hash host+path so signed URL refreshes hit the same file and
/// different mascots sharing a filename (e.g. idle-480.webm) never collide.
final class VideoCache: Sendable {
    static let shared = VideoCache()

    let cacheDir: URL
    private let coordinator: VideoDownloadCoordinator
    private let downloader: any VideoDownloading
    private let validateVideo: @Sendable (URL) async -> Bool
    private let validateImage: @Sendable (URL) async -> Bool
    private let validateSound: @Sendable (URL) async -> Bool
    private let validatedCacheKeys = ValidatedVideoCacheKeys()

    private convenience init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.init(
            cacheDir: base.appendingPathComponent("masko-agent/videos", isDirectory: true),
            downloader: URLSessionVideoDownloader(),
            validateVideo: { url in
                await Self.validatePlayableVideo(url)
            }
        )
    }

    init(
        cacheDir: URL,
        downloader: any VideoDownloading,
        validateVideo: @escaping @Sendable (URL) async -> Bool,
        validateImage: @escaping @Sendable (URL) async -> Bool = { await VideoCache.validateStillImage($0) },
        validateSound: @escaping @Sendable (URL) async -> Bool = { await VideoCache.validatePlayableSound($0) },
        coordinator: VideoDownloadCoordinator = VideoDownloadCoordinator()
    ) {
        self.cacheDir = cacheDir
        self.downloader = downloader
        self.validateVideo = validateVideo
        self.validateImage = validateImage
        self.validateSound = validateSound
        self.coordinator = coordinator
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    /// Stable cache key: hashes host+path only, ignores query string (signed
    /// URLs stay stable across signature refreshes), preserves file extension
    /// so AVPlayer can still infer the format.
    static func cacheKey(for url: URL) -> String {
        let canonical = (url.host ?? "") + url.path
        // Performance: called for every clip of every mascot at launch (176
        // of 1809 busy samples); a format string per byte was most of it.
        var hexBytes: [UInt8] = []
        hexBytes.reserveCapacity(32)
        for byte in SHA256.hash(data: Data(canonical.utf8)).prefix(16) {
            hexBytes.append(Self.hexDigits[Int(byte >> 4)])
            hexBytes.append(Self.hexDigits[Int(byte & 0x0F)])
        }
        let hash = String(decoding: hexBytes, as: UTF8.self)
        let ext = (url.path as NSString).pathExtension
        return ext.isEmpty ? hash : "\(hash).\(ext)"
    }

    /// Cache keys of every video an animation can play: the HEVC and the WebM
    /// file of each edge. Eviction never deletes a file with one of these keys.
    static func referencedCacheKeys(in videos: [MaskoAnimationVideos]) -> Set<String> {
        var keys = Set<String>()
        for edgeVideos in videos {
            for string in [edgeVideos.hevc, edgeVideos.webm].compactMap({ $0 }) {
                guard let url = URL(string: string) else { continue }
                keys.insert(cacheKey(for: url))
            }
        }
        return keys
    }

    /// Delete cached files that no installed mascot uses and that were
    /// downloaded more than `interval` ago (default 30 days). A file whose
    /// cache key is in `referencedKeys` stays whatever its age, so an
    /// installed mascot keeps playing from disk after its signed links
    /// expire. Only leftovers of removed mascots, older versions and previews
    /// are evicted.
    /// Performance: one directory listing and one stat per cached file, once
    /// per launch on a utility task.
    func evictStaleFiles(
        keeping referencedKeys: Set<String>,
        olderThan interval: TimeInterval = 30 * 24 * 60 * 60,
        now: Date = Date()
    ) {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-interval)
        guard let files = try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        var evicted = 0
        for file in files where !referencedKeys.contains(file.lastPathComponent) {
            if let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               modified < cutoff {
                try? fm.removeItem(at: file)
                evicted += 1
            }
        }
        if evicted > 0 {
            print("[masko-agent] VideoCache: evicted \(evicted) stale file(s)")
        }
    }

    /// Returns local file URL if cached, otherwise the original remote URL.
    func resolve(_ remoteURL: URL) -> URL {
        let local = cacheDir.appendingPathComponent(Self.cacheKey(for: remoteURL))
        if FileManager.default.fileExists(atPath: local.path) {
            return local
        }
        return remoteURL
    }

    // MARK: - Tiered preload + credential refresh

    /// Downloads the files the player plays for a mascot in the background
    /// (its clips, AV1 when they have one, and its sounds), so it shows at
    /// once when chosen. Never HEVC copies of AV1 clips or pose pictures.
    /// The caller owns the task lifetime, so changing or removing the active
    /// mascot can cancel the queued work. Expired links are renewed when the
    /// mascot launches (`MascotDeliveryPreparer`).
    func preload(config: MaskoAnimationConfig, marketplaceSlug: String? = nil) async {
        let files = await MainActor.run { MascotPlayableDelivery.resolve(config).document.mediaFiles }
        guard !Task.isCancelled else { return }
        let outcome = await downloadMascotMedia(files, priority: .background)
        guard !outcome.cancelled, !Task.isCancelled else { return }
        if outcome.expired.isEmpty && outcome.failed.isEmpty {
            print("[masko-agent] VideoCache: preload complete")
        } else {
            print("[masko-agent] VideoCache: preload incomplete (\(outcome.expired.count) expired, \(outcome.failed.count) failed)")
        }
    }

    enum InitialLoopPreloadResult: Equatable {
        case cached
        case downloaded
        case missingInitialLoop
        case forbidden
        case failed
    }

    func preloadInitialLoop(
        in config: MaskoAnimationConfig,
        progress: @escaping @Sendable (VideoPreparationProgress) -> Void = { _ in }
    ) async -> InitialLoopPreloadResult {
        // The clip the player plays first: AV1 when the release has it.
        let link: URL? = await MainActor.run {
            guard let edge = config.canonicalInitialLoopEdge else { return nil }
            return MascotPlayableDelivery.resolve(config).document.clipLink(edgeId: edge.id)
        }
        guard let link else { return .missingInitialLoop }
        switch await coordinatedDownload(link, priority: .foreground, progress: progress) {
        case .cached:
            progress(.ready(cacheHit: true))
            return .cached
        case .downloaded:
            return .downloaded
        case .expiredCredentials:
            return .forbidden
        case .retryableFailure, .failed, .cancelled:
            return .failed
        }
    }

    // MARK: - Download helpers

    private func coordinatedDownload(
        _ url: URL,
        priority: VideoDownloadPriority,
        operationID: String = UUID().uuidString,
        validate: (@Sendable (URL) async -> Bool)? = nil,
        progress: @escaping @Sendable (VideoPreparationProgress) -> Void
    ) async -> CoordinatedVideoDownloadOutcome {
        let validateFile = validate ?? validateVideo
        let key = Self.cacheKey(for: url)
        let destination = cacheDir.appendingPathComponent(key)
        if FileManager.default.fileExists(atPath: destination.path) {
            Self.logCacheEvent(
                "cache_hit",
                key: key,
                operationID: operationID,
                priority: priority,
                details: ["cache_hit": .bool(true)]
            )
            return .cached(destination)
        }

        let outcome = await coordinator.run(
            key: key,
            priority: priority,
            operationID: operationID,
            progress: progress,
            onQueued: {
                Self.logCacheEvent(
                    "download_queued",
                    key: key,
                    operationID: operationID,
                    priority: priority
                )
            },
            onJoined: { flightOperationID in
                Self.logCacheEvent(
                    "download_joined",
                    key: key,
                    operationID: operationID,
                    priority: priority,
                    details: [
                        "flight_operation_id": .string(flightOperationID)
                    ]
                )
            },
            onPromoted: {
                Self.logCacheEvent(
                    "download_promoted",
                    key: key,
                    operationID: operationID,
                    priority: .foreground,
                    details: ["from_priority": .string("background")]
                )
            }
        ) { [cacheDir, downloader, validateFile] effectivePriority, queueWaitMilliseconds, report in
            let operationStartedAt = ProcessInfo.processInfo.systemUptime
            for attempt in 1...2 {
                guard !Task.isCancelled else { return .cancelled }
                // AVFoundation uses the filename extension while resolving a
                // local asset. Keep the remote media extension on staging
                // files so a complete QuickTime/HEVC download is not rejected
                // merely because its temporary name has no `.mov` suffix.
                let mediaExtension = (url.path as NSString).pathExtension
                let stagingName = mediaExtension.isEmpty
                    ? ".partial-\(UUID().uuidString)"
                    : ".partial-\(UUID().uuidString).\(mediaExtension)"
                let stagingURL = cacheDir.appendingPathComponent(stagingName)
                defer { try? FileManager.default.removeItem(at: stagingURL) }
                do {
                    Self.logCacheEvent(
                        "download_started",
                        key: key,
                        operationID: operationID,
                        priority: effectivePriority,
                        details: [
                            "attempt": .int(attempt),
                            "queue_wait_ms": .int(queueWaitMilliseconds)
                        ]
                    )
                    let transferStartedAt = ProcessInfo.processInfo.systemUptime
                    let response = try await downloader.download(
                        from: url,
                        to: stagingURL
                    ) { received, expected in
                        report(.downloading(receivedBytes: received, expectedBytes: expected))
                    }
                    let transferMilliseconds = Int(
                        (ProcessInfo.processInfo.systemUptime - transferStartedAt) * 1_000
                    )
                    let receivedBytes = Self.fileSize(response.fileURL)
                    var responseDetails: [String: MaskoTimelineValue] = [
                        "attempt": .int(attempt),
                        "received_bytes": .int(Self.timelineInt(receivedBytes)),
                        "transfer_ms": .int(transferMilliseconds)
                    ]
                    if let statusCode = response.statusCode {
                        responseDetails["status_code"] = .int(statusCode)
                    }
                    Self.logCacheEvent(
                        "download_received",
                        key: key,
                        operationID: operationID,
                        priority: effectivePriority,
                        details: responseDetails
                    )
                    if let statusCode = response.statusCode, statusCode != 200 {
                        let body = try? Data(contentsOf: response.fileURL, options: .mappedIfSafe)
                        if Self.isExpiredCredentialResponse(statusCode: statusCode, body: body) {
                            Self.logCacheEvent(
                                "download_failed",
                                key: key,
                                operationID: operationID,
                                priority: effectivePriority,
                                outcome: .failure,
                                reason: "expired_credentials",
                                details: [
                                    "attempt": .int(attempt),
                                    "status_code": .int(statusCode)
                                ]
                            )
                            report(.failed)
                            return .expiredCredentials
                        }
                        if attempt == 1, Self.isRetryableStatusCode(statusCode) {
                            Self.logCacheEvent(
                                "retry_scheduled",
                                key: key,
                                operationID: operationID,
                                priority: effectivePriority,
                                reason: "retryable_http_status",
                                details: [
                                    "attempt": .int(attempt),
                                    "status_code": .int(statusCode)
                                ]
                            )
                            print("[masko-agent] VideoCache: retrying \(key) after HTTP \(statusCode)")
                            try? await Task.sleep(nanoseconds: 200_000_000)
                            continue
                        }
                        Self.logCacheEvent(
                            "download_failed",
                            key: key,
                            operationID: operationID,
                            priority: effectivePriority,
                            outcome: .failure,
                            reason: "http_status",
                            details: [
                                "attempt": .int(attempt),
                                "status_code": .int(statusCode)
                            ]
                        )
                        print("[masko-agent] VideoCache: \(key) HTTP \(statusCode)")
                        report(.failed)
                        return Self.isRetryableStatusCode(statusCode)
                            ? .retryableFailure
                            : .failed
                    }

                    report(.validating)
                    Self.logCacheEvent(
                        "validation_started",
                        key: key,
                        operationID: operationID,
                        priority: effectivePriority,
                        details: ["attempt": .int(attempt)]
                    )
                    let validationStartedAt = ProcessInfo.processInfo.systemUptime
                    let isValid = await validateFile(response.fileURL)
                    let validationMilliseconds = Int(
                        (ProcessInfo.processInfo.systemUptime - validationStartedAt) * 1_000
                    )
                    guard isValid else {
                        if attempt == 1 {
                            Self.logCacheEvent(
                                "retry_scheduled",
                                key: key,
                                operationID: operationID,
                                priority: effectivePriority,
                                reason: "invalid_video",
                                details: [
                                    "attempt": .int(attempt),
                                    "validation_ms": .int(validationMilliseconds)
                                ]
                            )
                            print("[masko-agent] VideoCache: retrying invalid video \(key)")
                            try? await Task.sleep(nanoseconds: 200_000_000)
                            continue
                        }
                        Self.logCacheEvent(
                            "validation_failed",
                            key: key,
                            operationID: operationID,
                            priority: effectivePriority,
                            outcome: .failure,
                            reason: "invalid_video",
                            details: [
                                "attempt": .int(attempt),
                                "validation_ms": .int(validationMilliseconds)
                            ]
                        )
                        print("[masko-agent] VideoCache: rejected invalid video \(key)")
                        report(.failed)
                        return .failed
                    }
                    Self.logCacheEvent(
                        "validation_succeeded",
                        key: key,
                        operationID: operationID,
                        priority: effectivePriority,
                        details: [
                            "attempt": .int(attempt),
                            "validation_ms": .int(validationMilliseconds)
                        ]
                    )

                    if FileManager.default.fileExists(atPath: destination.path) {
                        Self.logCacheEvent(
                            "published_by_peer",
                            key: key,
                            operationID: operationID,
                            priority: effectivePriority,
                            details: [
                                "attempt": .int(attempt),
                                "total_ms": .int(
                                    queueWaitMilliseconds + Int(
                                        (ProcessInfo.processInfo.systemUptime - operationStartedAt) * 1_000
                                    )
                                )
                            ]
                        )
                        return .cached(destination)
                    }

                    do {
                        try FileManager.default.moveItem(at: response.fileURL, to: destination)
                    } catch {
                        if FileManager.default.fileExists(atPath: destination.path) {
                            Self.logCacheEvent(
                                "published_by_peer",
                                key: key,
                                operationID: operationID,
                                priority: effectivePriority,
                                details: [
                                    "attempt": .int(attempt),
                                    "total_ms": .int(
                                        queueWaitMilliseconds + Int(
                                            (ProcessInfo.processInfo.systemUptime - operationStartedAt) * 1_000
                                        )
                                    )
                                ]
                            )
                            return .cached(destination)
                        }
                        throw error
                    }
                    Self.logCacheEvent(
                        "published",
                        key: key,
                        operationID: operationID,
                        priority: effectivePriority,
                        details: [
                            "attempt": .int(attempt),
                            "received_bytes": .int(Self.timelineInt(receivedBytes)),
                            "queue_wait_ms": .int(queueWaitMilliseconds),
                            "transfer_ms": .int(transferMilliseconds),
                            "validation_ms": .int(validationMilliseconds),
                            "total_ms": .int(
                                queueWaitMilliseconds + Int(
                                    (ProcessInfo.processInfo.systemUptime - operationStartedAt) * 1_000
                                )
                            )
                        ]
                    )
                    return .downloaded(destination)
                } catch {
                    if Task.isCancelled {
                        return .cancelled
                    }
                    if attempt == 1, !Task.isCancelled {
                        Self.logCacheEvent(
                            "retry_scheduled",
                            key: key,
                            operationID: operationID,
                            priority: effectivePriority,
                            reason: "transport_error",
                            details: Self.errorDetails(error, attempt: attempt)
                        )
                        print("[masko-agent] VideoCache: retrying \(key) after \(error.localizedDescription)")
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        continue
                    }
                    Self.logCacheEvent(
                        "download_failed",
                        key: key,
                        operationID: operationID,
                        priority: effectivePriority,
                        outcome: .failure,
                        reason: "transport_error",
                        details: Self.errorDetails(error, attempt: attempt)
                    )
                    print("[masko-agent] VideoCache: failed \(key) – \(error.localizedDescription)")
                    report(.failed)
                    return .retryableFailure
                }
            }
            report(.failed)
            return .failed
        }
        if case .cancelled = outcome {
            Self.logCacheEvent(
                "download_cancelled",
                key: key,
                operationID: operationID,
                priority: priority,
                outcome: .cancelled,
                reason: "request_cancelled"
            )
        }
        return outcome
    }

    private static func logCacheEvent(
        _ stage: String,
        key: String,
        operationID: String,
        priority: VideoDownloadPriority,
        outcome: MaskoTimelineOutcome = .success,
        reason: String? = nil,
        details: [String: MaskoTimelineValue] = [:]
    ) {
        var safeDetails = details
        safeDetails["stage"] = .string(stage)
        safeDetails["cache_key"] = .string(key)
        safeDetails["priority"] = .string(priority.timelineName)
        let ambientContext = MaskoTimelineScope.context
        MaskoDeveloperTimeline.shared.emit(
            .videoCacheEvent,
            source: "video-cache",
            context: MaskoTimelineContext(
                traceId: ambientContext?.traceId ?? operationID,
                parentEventId: ambientContext?.parentEventId,
                operationId: operationID
            ),
            level: .detail,
            outcome: outcome,
            reason: reason,
            playbackId: operationID,
            details: safeDetails
        )
    }

    private static func fileSize(_ url: URL) -> Int64 {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return Int64(size)
    }

    private static func timelineInt(_ value: Int64) -> Int {
        Int(clamping: value)
    }

    private static func errorDetails(_ error: Error, attempt: Int) -> [String: MaskoTimelineValue] {
        let error = error as NSError
        return [
            "attempt": .int(attempt),
            "error_domain": .string(error.domain),
            "error_code": .int(error.code)
        ]
    }

    // MARK: - A mascot's whole media: clips, still pictures and sounds

    /// Where a file of any kind lives once cached, whether it is there yet
    /// or not. The player gets these `file:` links only.
    func localFile(for remoteURL: URL) -> URL {
        cacheDir.appendingPathComponent(Self.cacheKey(for: remoteURL))
    }

    /// The files not on this Mac yet. An existence check only, so a launch
    /// with everything cached never waits; `repairMascotMedia` checks the
    /// files themselves afterwards.
    func missingMascotMedia(_ files: [MascotMediaFile]) -> [MascotMediaFile] {
        files.filter { !FileManager.default.fileExists(atPath: localFile(for: $0.url).path) }
    }

    struct MascotMediaOutcome: Sendable {
        /// Files whose signed link expired; a fresh delivery can fetch them.
        var expired: [MascotMediaFile] = []
        /// Files that could not be fetched now; a later pass tries again.
        var failed: [MascotMediaFile] = []
        var cancelled = false
    }

    /// Downloads the files not on this Mac yet, three at a time with the
    /// coordinator, and reports how much of the batch is done (0 to 1).
    /// Clips, pictures and sounds are each checked as what they are before
    /// they are kept.
    /// Performance: network only for missing files; one stat per file.
    func downloadMascotMedia(
        _ files: [MascotMediaFile],
        priority: VideoDownloadPriority,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async -> MascotMediaOutcome {
        let missing = missingMascotMedia(files)
        guard !missing.isEmpty else {
            progress(1)
            return MascotMediaOutcome()
        }
        let tracker = MascotMediaProgress(total: missing.count, report: progress)
        tracker.report()
        return await withTaskGroup(of: (Int, MascotMediaFile, CoordinatedVideoDownloadOutcome).self) { group in
            for (index, file) in missing.enumerated() {
                group.addTask { [self] in
                    let outcome = await coordinatedDownload(
                        file.url,
                        priority: priority,
                        validate: validator(for: file.kind)
                    ) { update in
                        if case let .downloading(received, expected) = update,
                           let expected, expected > 0 {
                            tracker.update(index: index, fraction: Double(received) / Double(expected))
                        }
                    }
                    return (index, file, outcome)
                }
            }
            var result = MascotMediaOutcome()
            for await (index, file, outcome) in group {
                switch outcome {
                case .cached, .downloaded:
                    break
                case .expiredCredentials:
                    result.expired.append(file)
                case .retryableFailure, .failed:
                    result.failed.append(file)
                case .cancelled:
                    result.cancelled = true
                }
                tracker.finish(index: index)
            }
            return result
        }
    }

    /// Checks the cached files themselves, once per launch each, and deletes
    /// the ones that cannot play, so the next download replaces them.
    /// Returns the files deleted.
    func repairMascotMedia(_ files: [MascotMediaFile]) async -> [MascotMediaFile] {
        var removed: [MascotMediaFile] = []
        for file in files {
            let local = localFile(for: file.url)
            guard FileManager.default.fileExists(atPath: local.path) else { continue }
            let key = Self.cacheKey(for: file.url)
            if await validatedCacheKeys.contains(key) { continue }
            if await validator(for: file.kind)(local) {
                await validatedCacheKeys.insert(key)
            } else {
                print("[masko-agent] VideoCache: evicting invalid cached \(file.kind.rawValue) \(local.lastPathComponent)")
                try? FileManager.default.removeItem(at: local)
                removed.append(file)
            }
        }
        return removed
    }

    private func validator(for kind: MascotMediaKind) -> @Sendable (URL) async -> Bool {
        switch kind {
        case .video: return validateVideo
        case .image: return validateImage
        case .sound: return validateSound
        }
    }

    static func validateStillImage(_ url: URL) async -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            return false
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }

    static func validatePlayableSound(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            return !tracks.isEmpty && duration.isValid && duration.seconds.isFinite && duration.seconds > 0
        } catch {
            return false
        }
    }

    private static func validatePlayableVideo(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration)
            guard duration.isValid, duration.seconds.isFinite, duration.seconds > 0 else { return false }
            // The Masko player decodes AV1 itself (dav1d when the Mac has no
            // AV1 chip), so AVFoundation calling it unplayable is expected:
            // a readable AV1 video track with a length is enough.
            if try await hasAV1VideoTrack(asset) { return true }
            return try await asset.load(.isPlayable)
        } catch {
            return false
        }
    }

    private static func hasAV1VideoTrack(_ asset: AVURLAsset) async throws -> Bool {
        for track in try await asset.loadTracks(withMediaType: .video) {
            let formats = try await track.load(.formatDescriptions)
            if formats.contains(where: { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_AV1 }) {
                return true
            }
        }
        return false
    }

    /// GCS V2 signed URLs return HTTP 400 with an `ExpiredToken` XML payload;
    /// other providers commonly use 401/403. Keep this parser independent of
    /// URLSession so the exact provider behavior stays regression-tested.
    static func isExpiredCredentialResponse(statusCode: Int, body: Data?) -> Bool {
        if statusCode == 401 || statusCode == 403 {
            return true
        }
        guard statusCode == 400,
              let body,
              let text = String(data: body, encoding: .utf8) else {
            return false
        }
        return text.contains("<Code>ExpiredToken</Code>") ||
            text.contains("\"code\":\"ExpiredToken\"")
    }

    private static func isRetryableStatusCode(_ statusCode: Int) -> Bool {
        statusCode == 408 || statusCode == 429 || (500...599).contains(statusCode)
    }

}

/// How far a batch of mascot media is, from per-file download progress.
private final class MascotMediaProgress: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Int
    private let reportFraction: @Sendable (Double) -> Void
    private var finished: Set<Int> = []
    private var partial: [Int: Double] = [:]

    init(total: Int, report: @escaping @Sendable (Double) -> Void) {
        self.total = max(1, total)
        self.reportFraction = report
    }

    func update(index: Int, fraction: Double) {
        lock.lock()
        if !finished.contains(index) {
            partial[index] = min(1, max(0, fraction))
        }
        let value = current()
        lock.unlock()
        reportFraction(value)
    }

    func finish(index: Int) {
        lock.lock()
        partial[index] = nil
        finished.insert(index)
        let value = current()
        lock.unlock()
        reportFraction(value)
    }

    func report() {
        lock.lock()
        let value = current()
        lock.unlock()
        reportFraction(value)
    }

    /// Finished files count whole; files under way count their part.
    private func current() -> Double {
        let inFlight = partial.values.reduce(0, +)
        return min(1, (Double(finished.count) + inFlight) / Double(total))
    }
}

private actor ValidatedVideoCacheKeys {
    private var keys: Set<String> = []

    func contains(_ key: String) -> Bool {
        keys.contains(key)
    }

    func insert(_ key: String) {
        keys.insert(key)
    }
}
