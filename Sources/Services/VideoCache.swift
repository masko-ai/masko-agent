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
    private let waitBeforePreloadRetry: @Sendable (_ delayNanoseconds: UInt64) async throws -> Void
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
        coordinator: VideoDownloadCoordinator = VideoDownloadCoordinator(),
        waitBeforePreloadRetry: @escaping @Sendable (UInt64) async throws -> Void = {
            try await Task.sleep(nanoseconds: $0)
        }
    ) {
        self.cacheDir = cacheDir
        self.downloader = downloader
        self.validateVideo = validateVideo
        self.validateImage = validateImage
        self.validateSound = validateSound
        self.coordinator = coordinator
        self.waitBeforePreloadRetry = waitBeforePreloadRetry
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    /// Stable cache key: hashes host+path only, ignores query string (signed
    /// URLs stay stable across signature refreshes), preserves file extension
    /// so AVPlayer can still infer the format.
    static func cacheKey(for url: URL) -> String {
        let canonical = (url.host ?? "") + url.path
        let hash = SHA256.hash(data: Data(canonical.utf8))
            .prefix(16)
            .map { String(format: "%02x", $0) }
            .joined()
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

    func prepareForPlayback(
        _ url: URL,
        operationID: String = UUID().uuidString,
        progress: @escaping @Sendable (VideoPreparationProgress) -> Void = { _ in }
    ) async -> PreparedVideo? {
        let key = Self.cacheKey(for: url)
        Self.logCacheEvent(
            "cache_check_started",
            key: key,
            operationID: operationID,
            priority: .foreground
        )
        if let cachedURL = await validatedCachedURL(for: url) {
            let duration = await Self.videoDurationSeconds(cachedURL)
            progress(.ready(cacheHit: true))
            Self.logCacheEvent(
                "playback_ready",
                key: key,
                operationID: operationID,
                priority: .foreground,
                details: [
                    "cache_hit": .bool(true),
                    "duration_seconds": Self.timelineDuration(duration)
                ]
            )
            return PreparedVideo(
                localURL: cachedURL,
                durationSeconds: duration,
                cacheHit: true
            )
        }
        Self.logCacheEvent(
            "cache_miss",
            key: key,
            operationID: operationID,
            priority: .foreground
        )

        let outcome = await coordinatedDownload(
            url,
            priority: .foreground,
            operationID: operationID,
            progress: progress
        )
        let localURL: URL
        let cacheHit: Bool
        switch outcome {
        case .cached(let url):
            localURL = url
            cacheHit = true
        case .downloaded(let url):
            localURL = url
            cacheHit = false
        case .expiredCredentials, .retryableFailure, .failed:
            progress(.failed)
            return nil
        case .cancelled:
            return nil
        }

        await validatedCacheKeys.insert(key)
        progress(.preparingPlayback)
        Self.logCacheEvent(
            "playback_preparing",
            key: key,
            operationID: operationID,
            priority: .foreground,
            details: ["cache_hit": .bool(cacheHit)]
        )
        let duration = await Self.videoDurationSeconds(localURL)
        progress(.ready(cacheHit: cacheHit))
        Self.logCacheEvent(
            "playback_ready",
            key: key,
            operationID: operationID,
            priority: .foreground,
            details: [
                "cache_hit": .bool(cacheHit),
                "duration_seconds": Self.timelineDuration(duration)
            ]
        )
        return PreparedVideo(
            localURL: localURL,
            durationSeconds: duration,
            cacheHit: cacheHit
        )
    }

    // MARK: - Tiered preload + credential refresh

    /// Download HEVC videos from config in priority order (P0, P1, P2 stay
    /// strictly ordered). The caller owns the task lifetime so changing or
    /// removing the active mascot can cancel all queued work from the
    /// superseded config; marketplace callers run it detached so installation
    /// does not wait for the complete graph.
    ///
    /// Runs one ordered pass across the graph before retrying transient
    /// failures, so one offline asset cannot keep the rest of the mascot from
    /// warming. With a `marketplaceSlug`, expired credentials make one call to
    /// the server to re-sign the config and retry the failed URLs together.
    func preload(config: MaskoAnimationConfig, marketplaceSlug: String? = nil) async {
        let classified = classifyEdges(config: config)
        let (p0, p1, p2) = dedupeTiers(classified)
        var retryable: [MascotMediaPreparationRequest] = []
        var expiredCredentials = Set<URL>()
        var hasTerminalFailure = false

        for (index, edges) in [p0, p1, p2].enumerated() {
            guard !Task.isCancelled else { return }
            let requests = warmupRequests(edges: edges, config: config)
            let result = await preloadBatch(
                requests,
                priority: index == 0 && marketplaceSlug != nil ? .foreground : .background
            )
            hasTerminalFailure = hasTerminalFailure || result.failed
            expiredCredentials.formUnion(result.expiredCredentials)

            let retryableKeys = Set(result.retryableFailures.map(Self.cacheKey(for:)))
            retryable.append(contentsOf: requests.filter { retryableKeys.contains($0.cacheKey) })
        }

        let retryResult = await retryWarmup(retryable)
        hasTerminalFailure = hasTerminalFailure || retryResult.failed
        expiredCredentials.formUnion(retryResult.expiredCredentials)
        if !expiredCredentials.isEmpty {
            if let marketplaceSlug {
                await refreshAndRetry(
                    slug: marketplaceSlug,
                    failedUrls: expiredCredentials
                )
            } else {
                hasTerminalFailure = true
            }
        }
        guard !Task.isCancelled else { return }
        if hasTerminalFailure {
            print("[masko-agent] VideoCache: preload incomplete due to non-retryable media")
        } else {
            print("[masko-agent] VideoCache: preload complete")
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
        onForbiddenRefresh: (() async -> MaskoAnimationConfig?)? = nil,
        progress: @escaping @Sendable (VideoPreparationProgress) -> Void = { _ in }
    ) async -> InitialLoopPreloadResult {
        guard let edge = config.canonicalInitialLoopEdge,
              let hevc = edge.videos.hevc,
              let url = URL(string: hevc) else {
            return .missingInitialLoop
        }

        if await validatedCachedURL(for: url) != nil {
            progress(.ready(cacheHit: true))
            return .cached
        }

        let result = await downloadAndDetectExpiredCredentials(
            urls: [url],
            priority: .foreground,
            progress: progress
        )
        if result.hasExpiredCredentials {
            guard let refreshedConfig = await onForbiddenRefresh?(),
                  let freshEdge = refreshedConfig.canonicalInitialLoopEdge,
                  let freshHevc = freshEdge.videos.hevc,
                  let freshURL = URL(string: freshHevc) else {
                return .forbidden
            }

            let retry = await downloadAndDetectExpiredCredentials(
                urls: [freshURL],
                priority: .foreground,
                progress: progress
            )
            if retry.hasExpiredCredentials {
                return .forbidden
            }
            guard await validatedCachedURL(for: freshURL) != nil else { return .failed }
            return .downloaded
        }

        guard await validatedCachedURL(for: url) != nil else { return .failed }
        return .downloaded
    }

    private func classifyEdges(
        config: MaskoAnimationConfig
    ) -> ([MaskoAnimationEdge], [MaskoAnimationEdge], [MaskoAnimationEdge]) {
        let initialId = config.initialNode
        var p0: [MaskoAnimationEdge] = []
        var p1: [MaskoAnimationEdge] = []
        var p2: [MaskoAnimationEdge] = []

        for edge in config.edges {
            if edge.source == initialId && edge.isLoop {
                p0.append(edge)
            } else if edge.source == initialId || edge.isLoop {
                p1.append(edge)
            } else {
                p2.append(edge)
            }
        }

        // Stable, auditable ordering within P1/P2: priority first, then edge ID.
        let ordered: (MaskoAnimationEdge, MaskoAnimationEdge) -> Bool = { lhs, rhs in
            let lhsPriority = lhs.priority ?? 0
            let rhsPriority = rhs.priority ?? 0
            return lhsPriority == rhsPriority ? lhs.id < rhs.id : lhsPriority > rhsPriority
        }
        p1.sort(by: ordered)
        p2.sort(by: ordered)

        return (p0, p1, p2)
    }

    private func dedupeTiers(
        _ tiers: ([MaskoAnimationEdge], [MaskoAnimationEdge], [MaskoAnimationEdge])
    ) -> ([MaskoAnimationEdge], [MaskoAnimationEdge], [MaskoAnimationEdge]) {
        var seen = Set<String>()
        func unique(_ edges: [MaskoAnimationEdge]) -> [MaskoAnimationEdge] {
            edges.filter { edge in
                guard let hevc = edge.videos.hevc,
                      let url = URL(string: hevc) else {
                    return false
                }
                return seen.insert(Self.cacheKey(for: url)).inserted
            }
        }
        return (unique(tiers.0), unique(tiers.1), unique(tiers.2))
    }

    // MARK: - Download helpers

    private struct BatchResult {
        var expiredCredentials: Set<URL> = []
        var retryableFailures: Set<URL> = []
        var failed = false
        var cancelled = false
        var hasExpiredCredentials: Bool { !expiredCredentials.isEmpty }
    }

    private struct BatchItem: Sendable {
        let url: URL
        let outcome: CoordinatedVideoDownloadOutcome
    }

    /// Download a batch. Returns URLs whose signed credentials expired so the
    /// caller can trigger one refresh for the whole failure cluster.
    private func downloadAndDetectExpiredCredentials(
        urls: [URL],
        priority: VideoDownloadPriority,
        operationIDs: [String: String] = [:],
        progress: @escaping @Sendable (VideoPreparationProgress) -> Void = { _ in }
    ) async -> BatchResult {
        var uncached: [URL] = []
        var seen = Set<String>()
        for url in urls {
            let key = Self.cacheKey(for: url)
            guard seen.insert(key).inserted else { continue }
            if await validatedCachedURL(for: url) != nil {
                Self.logCacheEvent(
                    "cache_hit",
                    key: key,
                    operationID: operationIDs[key] ?? UUID().uuidString,
                    priority: priority,
                    details: ["cache_hit": .bool(true)]
                )
            } else {
                uncached.append(url)
            }
        }
        guard !uncached.isEmpty else {
            progress(.ready(cacheHit: true))
            return BatchResult()
        }

        #if DEBUG
        let start = CFAbsoluteTimeGetCurrent()
        #endif

        let reportsSingleDownload = uncached.count == 1
        let itemProgress: @Sendable (VideoPreparationProgress) -> Void
        if reportsSingleDownload {
            itemProgress = progress
        } else {
            itemProgress = { _ in }
        }
        let result = await withTaskGroup(of: BatchItem.self) { group -> BatchResult in
            for url in uncached {
                group.addTask { [self, itemProgress] in
                    let outcome = await coordinatedDownload(
                        url,
                        priority: priority,
                        operationID: operationIDs[Self.cacheKey(for: url)] ?? UUID().uuidString,
                        progress: itemProgress
                    )
                    return BatchItem(url: url, outcome: outcome)
                }
            }
            var result = BatchResult()
            for await item in group {
                if case .expiredCredentials = item.outcome {
                    result.expiredCredentials.insert(item.url)
                } else if case .retryableFailure = item.outcome {
                    result.retryableFailures.insert(item.url)
                } else if case .failed = item.outcome {
                    result.failed = true
                } else if case .cancelled = item.outcome {
                    result.cancelled = true
                }
            }
            return result
        }

        if result.cancelled || Task.isCancelled {
            return result
        } else if result.hasExpiredCredentials || result.failed || !result.retryableFailures.isEmpty {
            progress(.failed)
        } else {
            progress(.ready(cacheHit: false))
        }

        #if DEBUG
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        await MainActor.run {
            PerfMonitor.shared.recordDuration(.videoCacheBatchPreparation, elapsed: elapsed, threshold: 250)
        }
        #endif

        return result
    }

    /// Retry transient failures after every priority tier had its first pass.
    /// Foreground playback can still join or promote any queued retry.
    private func retryWarmup(
        _ requests: [MascotMediaPreparationRequest]
    ) async -> BatchResult {
        var pending = requests
        var retryRound = 0
        var terminalResult = BatchResult()

        while !pending.isEmpty, !Task.isCancelled {
            retryRound += 1
            let delaySeconds = min(30, 1 << min(retryRound, 5))
            let delayNanoseconds = UInt64(delaySeconds) * 1_000_000_000
            for request in pending {
                Self.logCacheEvent(
                    "warmup_retry_scheduled",
                    key: request.cacheKey,
                    operationID: request.id,
                    priority: .background,
                    reason: "retryable_background_failure",
                    details: [
                        "purpose": .string(request.purpose.rawValue),
                        "retry_round": .int(retryRound),
                        "retry_delay_ms": .int(delaySeconds * 1_000)
                    ]
                )
            }
            print(
                "[masko-agent] VideoCache: retrying \(pending.count) warm-up asset(s)" +
                    " in \(delaySeconds)s (round \(retryRound))"
            )
            do {
                try await waitBeforePreloadRetry(delayNanoseconds)
            } catch {
                terminalResult.cancelled = true
                break
            }

            let result = await preloadBatch(
                pending,
                priority: .background,
                logRequests: false
            )
            terminalResult.expiredCredentials.formUnion(result.expiredCredentials)
            terminalResult.failed = terminalResult.failed || result.failed
            terminalResult.cancelled = terminalResult.cancelled || result.cancelled
            let retryableKeys = Set(result.retryableFailures.map(Self.cacheKey(for:)))
            pending = pending.filter { retryableKeys.contains($0.cacheKey) }
        }

        return terminalResult
    }

    private func preloadBatch(
        _ requests: [MascotMediaPreparationRequest],
        priority: VideoDownloadPriority,
        logRequests: Bool = true
    ) async -> BatchResult {
        for request in requests {
            if logRequests {
                MascotMediaPreparationTimeline.requested(request)
            }
        }
        let operationIDs = Dictionary(
            uniqueKeysWithValues: requests.map { ($0.cacheKey, $0.id) }
        )
        return await downloadAndDetectExpiredCredentials(
            urls: requests.map(\.remoteURL),
            priority: priority,
            operationIDs: operationIDs
        )
    }

    private func warmupRequests(
        edges: [MaskoAnimationEdge],
        config: MaskoAnimationConfig
    ) -> [MascotMediaPreparationRequest] {
        var seen = Set<String>()
        return edges.compactMap { edge in
            guard let hevc = edge.videos.hevc,
                  let url = URL(string: hevc) else {
                return nil
            }
            let key = Self.cacheKey(for: url)
            guard seen.insert(key).inserted else { return nil }
            return MascotMediaPreparationRequest(
                remoteURL: url,
                config: config,
                edge: edge,
                purpose: .cacheWarmup,
            )
        }
    }

    private func validatedCachedURL(for remoteURL: URL) async -> URL? {
        let localURL = cacheDir.appendingPathComponent(Self.cacheKey(for: remoteURL))
        guard FileManager.default.fileExists(atPath: localURL.path) else {
            return nil
        }
        let key = Self.cacheKey(for: remoteURL)
        if await validatedCacheKeys.contains(key) {
            return localURL
        }
        guard await validateVideo(localURL) else {
            print("[masko-agent] VideoCache: evicting invalid cached video \(localURL.lastPathComponent)")
            try? FileManager.default.removeItem(at: localURL)
            return nil
        }
        await validatedCacheKeys.insert(key)
        return localURL
    }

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

    private static func timelineDuration(_ value: Double?) -> MaskoTimelineValue {
        guard let value else { return .null }
        return .double(value)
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

        var isComplete: Bool { expired.isEmpty && failed.isEmpty && !cancelled }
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

    private static func videoDurationSeconds(_ url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration),
              duration.isValid,
              duration.seconds.isFinite,
              duration.seconds > 0 else {
            return nil
        }
        return duration.seconds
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

    /// Ask the server for fresh signed URLs, then retry the failed downloads.
    /// One refresh per failure cluster, with no recursion if the retry also
    /// reports expired credentials. Distinguishes three failure modes:
    ///
    ///   - 402 / 404 from the server → ownership was revoked (refund, creator
    ///     delisting, org membership lost). Emit a durable inbox entry so the
    ///     user isn't left with silently-broken animations.
    ///   - retry still expired after refresh → delivery failure. Ownership was
    ///     just confirmed, so do not misreport this as revocation.
    ///   - network / 5xx → transient, silent. Next playback attempt will try
    ///     again.
    private func refreshAndRetry(slug: String, failedUrls: Set<URL>) async {
        print("[masko-agent] VideoCache: expired credentials on \(failedUrls.count) URL(s), refreshing \(slug)")
        let outcome = await MascotStore.fetchMarketplaceConfigOutcome(slug: slug)

        switch outcome {
        case .success(let fresh):
            guard let freshConfig = fresh.playableConfig else { return }
            // Map each failed URL to a fresh one using cache-key equality —
            // the key is stable across signature refreshes because it hashes
            // host+path only.
            let freshByKey: [String: URL] = Dictionary(
                uniqueKeysWithValues: freshConfig.edges
                    .compactMap { $0.videos.hevc }
                    .compactMap { URL(string: $0) }
                    .map { (Self.cacheKey(for: $0), $0) }
            )
            let retryUrls = failedUrls.compactMap { failed -> URL? in
                freshByKey[Self.cacheKey(for: failed)]
            }
            guard !retryUrls.isEmpty else { return }

            let retryResult = await downloadAndDetectExpiredCredentials(
                urls: retryUrls,
                priority: .background
            )
            if retryResult.hasExpiredCredentials {
                // The config endpoint just confirmed ownership. A second
                // expiry response is a delivery failure, not revocation.
                print("[masko-agent] VideoCache: credentials still expired after refresh for \(slug)")
            }

        case .revoked, .notFound, .needsDesktopAuth, .accountMismatch, .tokenExpired, .tokenUsed, .listingReplaced:
            // Server explicitly says the user doesn't own this listing (or
            // it's been delisted).
            // Cached frames keep playing offline; new animations cannot load.
            print("[masko-agent] VideoCache: access revoked for \(slug) (reason=server-rejected)")

        case .other, .transport:
            // Transient. The next playback will reattempt the refresh on its next expired-credential response.
            print("[masko-agent] VideoCache: refresh failed for \(slug) (transient)")
        }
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
