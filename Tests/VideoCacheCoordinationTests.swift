import Foundation
import XCTest
@testable import masko

final class VideoCacheCoordinationTests: XCTestCase {
    func testConcurrentRequestsShareOneDownloadAndPublishOneLocalFile() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let downloader = RecordingVideoDownloader(delayNanoseconds: 80_000_000)
        let cache = VideoCache(
            cacheDir: fixture.directory,
            downloader: downloader,
            validateVideo: { _ in true }
        )
        let config = makeInitialLoopConfig(fixture.remoteURL)
        let firstProgress = VideoProgressRecorder()
        let secondProgress = VideoProgressRecorder()

        async let first = cache.preloadInitialLoop(in: config, progress: { progress in
            Task { await firstProgress.record(progress) }
        })
        async let second = cache.preloadInitialLoop(in: config, progress: { progress in
            Task { await secondProgress.record(progress) }
        })
        let (firstResult, secondResult) = await (first, second)
        let downloadCallCount = await downloader.callCount()
        let firstReportedProgress = await firstProgress.containsDownloadProgress()
        let secondReportedProgress = await secondProgress.containsDownloadProgress()
        let localURL = cache.resolve(fixture.remoteURL)

        XCTAssertEqual(downloadCallCount, 1)
        XCTAssertEqual(firstResult, .downloaded)
        XCTAssertEqual(secondResult, .downloaded)
        XCTAssertNotEqual(localURL, fixture.remoteURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: localURL.path))
        XCTAssertTrue(firstReportedProgress)
        XCTAssertTrue(secondReportedProgress)
    }

    func testPartialOrInvalidDownloadIsNeverPublishedAsCached() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let downloader = RecordingVideoDownloader(delayNanoseconds: 20_000_000)
        let cache = VideoCache(
            cacheDir: fixture.directory,
            downloader: downloader,
            validateVideo: { _ in false }
        )

        let result = await cache.preloadInitialLoop(in: makeInitialLoopConfig(fixture.remoteURL))

        XCTAssertEqual(result, .failed)
        XCTAssertEqual(cache.resolve(fixture.remoteURL), fixture.remoteURL)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(at: fixture.directory, includingPropertiesForKeys: nil),
            []
        )
    }

    func testCompletedDownloadBecomesAnImmediateCacheHit() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let downloader = RecordingVideoDownloader(delayNanoseconds: 0)
        let cache = VideoCache(
            cacheDir: fixture.directory,
            downloader: downloader,
            validateVideo: { _ in true }
        )
        let config = makeInitialLoopConfig(fixture.remoteURL)
        let cacheHitProgress = VideoProgressRecorder()

        let downloaded = await cache.preloadInitialLoop(in: config)
        let cached = await cache.preloadInitialLoop(in: config, progress: { progress in
            Task { await cacheHitProgress.record(progress) }
        })
        try await Task.sleep(nanoseconds: 10_000_000)
        let downloadCallCount = await downloader.callCount()
        let cacheHitReportedReady = await cacheHitProgress.containsReadyProgress()
        let cacheHitReportedDownloadWork = await cacheHitProgress.containsDownloadWork()

        XCTAssertEqual(downloaded, .downloaded)
        XCTAssertEqual(cached, .cached)
        XCTAssertNotEqual(cache.resolve(fixture.remoteURL), fixture.remoteURL)
        XCTAssertEqual(downloadCallCount, 1)
        XCTAssertTrue(cacheHitReportedReady)
        XCTAssertFalse(cacheHitReportedDownloadWork)
    }

    func testTransientServerFailureRetriesBeforeReportingFailure() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let downloader = RecordingVideoDownloader(
            delayNanoseconds: 0,
            firstStatusCode: 503
        )
        let cache = VideoCache(
            cacheDir: fixture.directory,
            downloader: downloader,
            validateVideo: { _ in true }
        )

        let result = await cache.preloadInitialLoop(in: makeInitialLoopConfig(fixture.remoteURL))
        let downloadCallCount = await downloader.callCount()

        XCTAssertEqual(result, .downloaded)
        XCTAssertEqual(downloadCallCount, 2)
    }

    func testWarmupEvictsInvalidCacheEntryBeforeReportingComplete() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let cachedURL = fixture.directory.appendingPathComponent(
            VideoCache.cacheKey(for: fixture.remoteURL)
        )
        try Data("broken-cache-entry".utf8).write(to: cachedURL)
        let downloader = RecordingVideoDownloader(delayNanoseconds: 0)
        let cache = VideoCache(
            cacheDir: fixture.directory,
            downloader: downloader,
            validateVideo: { $0.lastPathComponent.hasPrefix(".partial-") }
        )
        let config = makeWarmupConfig(
            idleURL: fixture.remoteURL,
            transitionURL: fixture.remoteURL,
            distantURL: fixture.remoteURL
        )

        await cache.preload(config: config)
        let downloadCount = await downloader.callCount()

        XCTAssertEqual(downloadCount, 1)
        XCTAssertEqual(try Data(contentsOf: cachedURL), Data("test-video".utf8))
    }

    func testStagingFilePreservesRemoteVideoExtensionForAVFoundation() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let downloader = RecordingVideoDownloader(delayNanoseconds: 0)
        let stagingValidator = ValidatedVideoExtensionRecorder()
        let cache = VideoCache(
            cacheDir: fixture.directory,
            downloader: downloader,
            validateVideo: { url in
                if url.lastPathComponent.hasPrefix(".partial-") {
                    await stagingValidator.record(url.pathExtension)
                }
                return true
            }
        )

        let result = await cache.preloadInitialLoop(in: makeInitialLoopConfig(fixture.remoteURL))
        let stagingExtensions = await stagingValidator.extensions()

        XCTAssertEqual(result, .downloaded)
        XCTAssertEqual(stagingExtensions, ["mov"])
    }

    func testDownloadWritesOrderedPrivacySafeTimelineStages() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let timelineFile = fixture.directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: fixture.directory,
            fileURL: timelineFile
        ))
        let cache = VideoCache(
            cacheDir: fixture.directory.appendingPathComponent("videos", isDirectory: true),
            downloader: RecordingVideoDownloader(delayNanoseconds: 0),
            validateVideo: { _ in true }
        )
        let config = makeInitialLoopConfig(fixture.remoteURL)

        let result = await MaskoDeveloperTimeline.withWriter(timeline) {
            await cache.preloadInitialLoop(in: config)
        }
        timeline.flush()

        XCTAssertEqual(result, .downloaded)
        let text = try String(contentsOf: timelineFile, encoding: .utf8)
        XCTAssertFalse(text.contains(fixture.remoteURL.absoluteString))
        XCTAssertFalse(text.contains("signature=one"))
        XCTAssertFalse(text.contains("media.example.test"))

        let rows = try readTimelineRows(timelineFile).filter {
            $0["event"] as? String == "video.cache.event"
        }
        let stages = rows.compactMap { row in
            (row["details"] as? [String: Any])?["stage"] as? String
        }
        XCTAssertEqual(stages, [
            "download_queued",
            "download_started",
            "download_received",
            "validation_started",
            "validation_succeeded",
            "published"
        ])
        // One download is one operation: every row carries the same id.
        let operationIDs = Set(rows.compactMap { $0["operation_id"] as? String })
        XCTAssertEqual(operationIDs.count, 1)
        XCTAssertEqual(Set(rows.compactMap { $0["playback_id"] as? String }), operationIDs)
        XCTAssertEqual(Set(rows.compactMap { $0["trace_id"] as? String }), operationIDs)

        let published = try XCTUnwrap(rows.first { row in
            (row["details"] as? [String: Any])?["stage"] as? String == "published"
        })
        let publishedDetails = try XCTUnwrap(published["details"] as? [String: Any])
        XCTAssertEqual(publishedDetails["received_bytes"] as? Int, 10)
        XCTAssertEqual(publishedDetails["priority"] as? String, "foreground")
        XCTAssertEqual(
            publishedDetails["cache_key"] as? String,
            VideoCache.cacheKey(for: fixture.remoteURL)
        )
        XCTAssertNotNil(publishedDetails["queue_wait_ms"] as? Int)
        XCTAssertNotNil(publishedDetails["transfer_ms"] as? Int)
        XCTAssertNotNil(publishedDetails["validation_ms"] as? Int)
        XCTAssertNotNil(publishedDetails["total_ms"] as? Int)
    }

    func testOpeningMascotWarmsEveryUniqueGraphAnimationWithSemanticCorrelation() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let timelineFile = fixture.directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: fixture.directory,
            fileURL: timelineFile
        ))
        let downloader = RecordingVideoDownloader(delayNanoseconds: 0)
        let cache = VideoCache(
            cacheDir: fixture.directory.appendingPathComponent("videos", isDirectory: true),
            downloader: downloader,
            validateVideo: { _ in true }
        )
        let transitionURL = URL(string: "https://media.example.test/mascots/idle-to-active.mov")!
        let distantURL = URL(string: "https://media.example.test/mascots/active-to-done.mov")!
        let config = makeWarmupConfig(
            idleURL: fixture.remoteURL,
            transitionURL: transitionURL,
            distantURL: distantURL
        )

        await MaskoDeveloperTimeline.withWriter(timeline) {
            await cache.preload(config: config)
        }
        timeline.flush()

        let downloadCount = await downloader.callCount()
        XCTAssertEqual(downloadCount, 3)
        for url in [fixture.remoteURL, transitionURL, distantURL] {
            XCTAssertNotEqual(cache.resolve(url), url)
            XCTAssertTrue(FileManager.default.fileExists(atPath: cache.resolve(url).path))
        }

        let rows = try readTimelineRows(timelineFile)
        let requests = rows.filter { $0["event"] as? String == "media.preparation.event" }
        XCTAssertEqual(requests.compactMap {
            ($0["details"] as? [String: Any])?["animation_name"] as? String
        }, ["Idle loop", "Idle to Active", "Active to Done"])
        XCTAssertEqual(Set(requests.compactMap {
            ($0["details"] as? [String: Any])?["purpose"] as? String
        }), ["cache_warmup"])

        let requestIDs = Set(requests.compactMap { $0["playback_id"] as? String })
        let cacheOperationIDs = Set(rows.compactMap { row -> String? in
            guard row["event"] as? String == "video.cache.event" else { return nil }
            return row["playback_id"] as? String
        })
        XCTAssertEqual(requestIDs.count, 3)
        XCTAssertTrue(requestIDs.isSubset(of: cacheOperationIDs))
    }

    func testOpenMascotWarmsLowerTiersBeforeRetryingTemporaryOfflineFailure() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let timelineFile = fixture.directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: fixture.directory,
            fileURL: timelineFile
        ))
        let downloader = RecordingVideoDownloader(
            delayNanoseconds: 0,
            transportFailureCount: 2
        )
        let retryDelays = ThreadSafeUInt64Recorder()
        let callsBeforeRetry = ThreadSafeUInt64Recorder()
        let cache = VideoCache(
            cacheDir: fixture.directory.appendingPathComponent("videos", isDirectory: true),
            downloader: downloader,
            validateVideo: { _ in true },
            waitBeforePreloadRetry: { delay in
                retryDelays.record(delay)
                callsBeforeRetry.record(UInt64(await downloader.callCount()))
            }
        )
        let transitionURL = URL(string: "https://media.example.test/mascots/idle-to-active.mov")!
        let distantURL = URL(string: "https://media.example.test/mascots/active-to-done.mov")!
        let config = makeWarmupConfig(
            idleURL: fixture.remoteURL,
            transitionURL: transitionURL,
            distantURL: distantURL
        )

        await MaskoDeveloperTimeline.withWriter(timeline) {
            await cache.preload(config: config)
        }
        timeline.flush()

        let downloadCount = await downloader.callCount()
        XCTAssertEqual(downloadCount, 5)
        XCTAssertEqual(retryDelays.values(), [2_000_000_000])
        XCTAssertEqual(callsBeforeRetry.values(), [4])
        for url in [fixture.remoteURL, transitionURL, distantURL] {
            XCTAssertNotEqual(cache.resolve(url), url)
        }

        let rows = try readTimelineRows(timelineFile)
        let requests = rows.filter { $0["event"] as? String == "media.preparation.event" }
        XCTAssertEqual(requests.count, 3)
        let requestID = try XCTUnwrap(requests.first?["playback_id"] as? String)
        let warmupRetries = rows.filter { row in
            guard row["event"] as? String == "video.cache.event" else { return false }
            return (row["details"] as? [String: Any])?["stage"] as? String
                == "warmup_retry_scheduled"
        }
        XCTAssertEqual(warmupRetries.count, 1)
        XCTAssertEqual(warmupRetries.first?["playback_id"] as? String, requestID)
    }

    func testJoinedRequestTracePointsToTheExistingDownloadFlight() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let timelineFile = fixture.directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: fixture.directory,
            fileURL: timelineFile
        ))
        let downloader = RecordingVideoDownloader(delayNanoseconds: 80_000_000)
        let cache = VideoCache(
            cacheDir: fixture.directory.appendingPathComponent("videos", isDirectory: true),
            downloader: downloader,
            validateVideo: { _ in true }
        )
        let config = makeInitialLoopConfig(fixture.remoteURL)

        await MaskoDeveloperTimeline.withWriter(timeline) {
            let firstFlight = Task {
                await cache.preloadInitialLoop(in: config)
            }
            let started = await waitUntilAsync {
                await downloader.callCount() == 1
            }
            XCTAssertTrue(started)
            let joiner = Task {
                await cache.preloadInitialLoop(in: config)
            }
            let firstResult = await firstFlight.value
            let joinerResult = await joiner.value
            XCTAssertEqual(firstResult, .downloaded)
            XCTAssertEqual(joinerResult, .downloaded)
        }
        timeline.flush()

        let rows = try readTimelineRows(timelineFile)
        let stage: ([String: Any]) -> String? = { row in
            (row["details"] as? [String: Any])?["stage"] as? String
        }
        let published = try XCTUnwrap(rows.first { stage($0) == "published" })
        let flightID = try XCTUnwrap(published["playback_id"] as? String)
        let joined = try XCTUnwrap(rows.first { stage($0) == "download_joined" })
        let joinedDetails = try XCTUnwrap(joined["details"] as? [String: Any])
        XCTAssertEqual(joinedDetails["flight_operation_id"] as? String, flightID)
        XCTAssertNotEqual(joined["playback_id"] as? String, flightID)
    }

    func testForegroundRequestPromotesQueuedBackgroundFlightWithoutDuplicatingIt() async {
        let coordinator = VideoDownloadCoordinator(globalLimit: 1, backgroundLimit: 1)
        let blocker = VideoDownloadTestGate()
        let starts = ThreadSafeStringRecorder()
        let queueEvents = ThreadSafeStringRecorder()
        let promotions = ThreadSafeStringRecorder()

        let active = Task {
            await coordinator.run(
                key: "active",
                priority: .background,
                progress: { _ in }
            ) { priority, _, _ in
                starts.record("active:\(priority.timelineName)")
                await blocker.wait()
                return .failed
            }
        }
        let activeStarted = await waitUntil { starts.values().contains("active:background") }
        XCTAssertTrue(activeStarted)

        let other = Task {
            await coordinator.run(
                key: "other",
                priority: .background,
                progress: { _ in },
                onQueued: { queueEvents.record("other") }
            ) { priority, _, _ in
                starts.record("other:\(priority.timelineName)")
                return .failed
            }
        }
        let wantedBackground = Task {
            await coordinator.run(
                key: "wanted",
                priority: .background,
                progress: { _ in },
                onQueued: { queueEvents.record("wanted") },
                onPromoted: { promotions.record("wanted") }
            ) { priority, _, _ in
                starts.record("wanted:\(priority.timelineName)")
                return .failed
            }
        }
        let backgroundFlightsQueued = await waitUntil {
            Set(queueEvents.values()).isSuperset(of: ["other", "wanted"])
        }
        XCTAssertTrue(backgroundFlightsQueued)

        let wantedForeground = Task {
            await coordinator.run(
                key: "wanted",
                priority: .foreground,
                progress: { _ in }
            ) { _, _, _ in
                starts.record("duplicate-wanted")
                return .failed
            }
        }
        let wantedPromoted = await waitUntil { promotions.values() == ["wanted"] }
        XCTAssertTrue(wantedPromoted)
        await blocker.open()

        _ = await (active.value, other.value, wantedBackground.value, wantedForeground.value)
        XCTAssertEqual(
            starts.values(),
            ["active:background", "wanted:foreground", "other:background"]
        )
    }

    func testCancellingOnlyWaiterRemovesQueuedBackgroundFlight() async {
        let coordinator = VideoDownloadCoordinator(globalLimit: 1, backgroundLimit: 1)
        let blocker = VideoDownloadTestGate()
        let starts = ThreadSafeStringRecorder()
        let queueEvents = ThreadSafeStringRecorder()

        let active = Task {
            await coordinator.run(
                key: "active",
                priority: .background,
                progress: { _ in }
            ) { _, _, _ in
                starts.record("active")
                await blocker.wait()
                return .failed
            }
        }
        let activeStarted = await waitUntil { starts.values() == ["active"] }
        XCTAssertTrue(activeStarted)

        let obsolete = Task {
            await coordinator.run(
                key: "obsolete",
                priority: .background,
                progress: { _ in },
                onQueued: { queueEvents.record("obsolete") }
            ) { _, _, _ in
                starts.record("obsolete")
                return .failed
            }
        }
        let obsoleteQueued = await waitUntil { queueEvents.values() == ["obsolete"] }
        XCTAssertTrue(obsoleteQueued)
        obsolete.cancel()
        let obsoleteResult = await obsolete.value
        await blocker.open()
        _ = await active.value

        if case .cancelled = obsoleteResult {
            XCTAssertEqual(starts.values(), ["active"])
        } else {
            XCTFail("Expected the queued flight to be cancelled")
        }
    }

    func testQueuedDownloadCancellationWritesATerminalTimelineEvent() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let timelineFile = fixture.directory.appendingPathComponent("timeline.jsonl")
        let timeline = MaskoDeveloperTimeline(configuration: .init(
            enabled: true,
            directory: fixture.directory,
            fileURL: timelineFile
        ))
        let downloader = RecordingVideoDownloader(delayNanoseconds: 200_000_000)
        let cache = VideoCache(
            cacheDir: fixture.directory.appendingPathComponent("videos", isDirectory: true),
            downloader: downloader,
            validateVideo: { _ in true },
            coordinator: VideoDownloadCoordinator(globalLimit: 1, backgroundLimit: 1)
        )
        let obsoleteURL = try XCTUnwrap(
            URL(string: "https://media.example.test/mascots/obsolete.mov?signature=two")
        )
        let activeConfig = makeInitialLoopConfig(fixture.remoteURL)
        let obsoleteConfig = makeInitialLoopConfig(obsoleteURL)
        let obsoleteProgress = VideoProgressRecorder()

        await MaskoDeveloperTimeline.withWriter(timeline) {
            let active = Task {
                await cache.preloadInitialLoop(in: activeConfig)
            }
            let activeStarted = await waitUntilAsync {
                await downloader.callCount() == 1
            }
            XCTAssertTrue(activeStarted)

            let obsolete = Task {
                await cache.preloadInitialLoop(in: obsoleteConfig, progress: { progress in
                    Task { await obsoleteProgress.record(progress) }
                })
            }
            let obsoleteQueued = await waitUntilAsync {
                await obsoleteProgress.containsQueuedProgress()
            }
            XCTAssertTrue(obsoleteQueued)
            obsolete.cancel()

            let obsoleteResult = await obsolete.value
            let activeResult = await active.value
            XCTAssertEqual(obsoleteResult, .failed)
            XCTAssertEqual(activeResult, .downloaded)
        }
        timeline.flush()

        let downloadCallCount = await downloader.callCount()
        XCTAssertEqual(downloadCallCount, 1)
        XCTAssertEqual(cache.resolve(obsoleteURL), obsoleteURL)
        let stages = try readTimelineRows(timelineFile)
            .filter {
                ($0["details"] as? [String: Any])?["cache_key"] as? String
                    == VideoCache.cacheKey(for: obsoleteURL)
            }
            .compactMap { ($0["details"] as? [String: Any])?["stage"] as? String }
        XCTAssertEqual(stages, [
            "download_queued",
            "download_cancelled"
        ])
    }

    private func waitUntil(
        timeout: TimeInterval = 1,
        _ predicate: @escaping () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return predicate()
    }

    private func waitUntilAsync(
        timeout: TimeInterval = 1,
        _ predicate: @escaping () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await predicate() { return true }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return await predicate()
    }

    private func makeFixture() throws -> (directory: URL, remoteURL: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-video-cache-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (
            directory,
            URL(string: "https://media.example.test/mascots/idle.mov?signature=one")!
        )
    }

    /// A mascot whose resting loop is `url`: the clip the app fetches first
    /// when a mascot opens, through `preloadInitialLoop`.
    private func makeInitialLoopConfig(_ url: URL) -> MaskoAnimationConfig {
        makeWarmupConfig(idleURL: url, transitionURL: url, distantURL: url)
    }

    private func makeWarmupConfig(
        idleURL: URL,
        transitionURL: URL,
        distantURL: URL
    ) -> MaskoAnimationConfig {
        let videos: (URL) -> MaskoAnimationVideos = {
            MaskoAnimationVideos(webm: nil, hevc: $0.absoluteString)
        }
        let edge: (
            String,
            String,
            String,
            Bool,
            URL
        ) -> MaskoAnimationEdge = { id, source, target, isLoop, url in
            MaskoAnimationEdge(
                id: id,
                source: source,
                target: target,
                isLoop: isLoop,
                duration: 1,
                videos: videos(url),
                speed: 1
            )
        }
        return MaskoAnimationConfig(
            version: "1.0",
            name: "Warmup Test",
            initialNode: "idle",
            autoPlay: true,
            nodes: [
                MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil),
                MaskoAnimationNode(id: "active", name: "Active", transparentThumbnailUrl: nil),
                MaskoAnimationNode(id: "done", name: "Done", transparentThumbnailUrl: nil)
            ],
            edges: [
                edge("idle-loop", "idle", "idle", true, idleURL),
                edge("idle-to-active", "idle", "active", false, transitionURL),
                edge("active-loop-shared", "active", "active", true, idleURL),
                edge("active-to-done", "active", "done", false, distantURL)
            ]
        )
    }

    private func readTimelineRows(_ file: URL) throws -> [[String: Any]] {
        let text = try String(contentsOf: file, encoding: .utf8)
        return try text.split(separator: "\n").map { line in
            let data = try XCTUnwrap(String(line).data(using: .utf8))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
    }
}

private final class ThreadSafeStringRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedValues: [String] = []

    func record(_ value: String) {
        lock.lock()
        recordedValues.append(value)
        lock.unlock()
    }

    func values() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return recordedValues
    }
}

private final class ThreadSafeUInt64Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recordedValues: [UInt64] = []

    func record(_ value: UInt64) {
        lock.lock()
        recordedValues.append(value)
        lock.unlock()
    }

    func values() -> [UInt64] {
        lock.lock()
        defer { lock.unlock() }
        return recordedValues
    }
}

private actor VideoDownloadTestGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

private actor VideoDownloadCallCounter {
    private var value = 0

    func increment() -> Int {
        value += 1
        return value
    }

    func count() -> Int {
        value
    }
}

private struct RecordingVideoDownloader: VideoDownloading {
    private let counter = VideoDownloadCallCounter()
    let delayNanoseconds: UInt64
    var firstStatusCode: Int? = nil
    var transportFailureCount = 0

    func download(
        from url: URL,
        to stagingURL: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> VideoDownloadResponse {
        let call = await counter.increment()
        progress(4, 12)
        if delayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: delayNanoseconds)
        }
        if call <= transportFailureCount {
            throw URLError(.notConnectedToInternet)
        }
        try Data("test-video".utf8).write(to: stagingURL, options: .atomic)
        progress(12, 12)
        let statusCode = call == 1 ? firstStatusCode ?? 200 : 200
        return VideoDownloadResponse(statusCode: statusCode, fileURL: stagingURL)
    }

    func callCount() async -> Int {
        await counter.count()
    }
}

private actor VideoProgressRecorder {
    private var updates: [VideoPreparationProgress] = []

    func record(_ progress: VideoPreparationProgress) {
        updates.append(progress)
    }

    func containsDownloadProgress() -> Bool {
        updates.contains { progress in
            if case .downloading = progress {
                return true
            }
            return false
        }
    }

    /// Whether any step of a real download was reported (waiting for a slot,
    /// receiving bytes, checking the file).
    func containsDownloadWork() -> Bool {
        updates.contains { progress in
            switch progress {
            case .queued, .downloading, .validating:
                return true
            case .checkingCache, .ready, .failed:
                return false
            }
        }
    }

    func containsReadyProgress() -> Bool {
        updates.contains { progress in
            if case .ready = progress {
                return true
            }
            return false
        }
    }

    func containsQueuedProgress() -> Bool {
        updates.contains(.queued)
    }
}

private actor ValidatedVideoExtensionRecorder {
    private var values: [String] = []

    func record(_ value: String) {
        values.append(value)
    }

    func extensions() -> [String] {
        values
    }
}
