import Foundation
import XCTest
@testable import masko

/// Installed mascots keep their cached videos whatever their age. Only files
/// no installed mascot uses are evicted after 30 days.
final class VideoCacheEvictionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("video-cache-eviction-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testEvictionKeepsOldFilesAnInstalledMascotStillUses() throws {
        let cacheDir = root.appendingPathComponent("videos", isDirectory: true)
        let cache = VideoCache(
            cacheDir: cacheDir,
            downloader: UnusedVideoDownloader(),
            validateVideo: { _ in true }
        )
        let now = Date()
        let used = URL(string: "https://cdn.example.com/ko/idle.mov?sig=old")!
        let leftover = URL(string: "https://cdn.example.com/removed-mascot/idle.mov")!
        let recent = URL(string: "https://cdn.example.com/preview/idle.mov")!
        try writeCachedFile(for: used, in: cacheDir, downloadedDaysAgo: 90, now: now)
        try writeCachedFile(for: leftover, in: cacheDir, downloadedDaysAgo: 31, now: now)
        try writeCachedFile(for: recent, in: cacheDir, downloadedDaysAgo: 2, now: now)

        // The installed config carries a newer signature for the same file.
        // The key ignores the query, so the old download still counts as used.
        let installedKeys = VideoCache.referencedCacheKeys(in: [
            MaskoAnimationVideos(webm: nil, hevc: "https://cdn.example.com/ko/idle.mov?sig=new"),
        ])
        cache.evictStaleFiles(keeping: installedKeys, now: now)

        XCTAssertTrue(cachedFileExists(for: used, in: cacheDir))
        XCTAssertFalse(cachedFileExists(for: leftover, in: cacheDir))
        XCTAssertTrue(cachedFileExists(for: recent, in: cacheDir))
    }

    func testInstalledKeysCoverEveryAccountOnThisMac() throws {
        let appSupport = root.appendingPathComponent("app-support", isDirectory: true)
        try writeMascots(
            [savedMascotJSON(hevc: "https://cdn.example.com/root/idle.mov", webm: nil)],
            in: appSupport
        )
        // A newer build may write a value this build cannot decode as a
        // SavedMascot. The video scan still reads the edges.
        var futureEntry = try savedMascotJSON(
            hevc: "https://cdn.example.com/account-a/idle.mov",
            webm: "https://cdn.example.com/account-a/idle.webm"
        )
        futureEntry["resourceKind"] = "library_from_a_newer_build"
        try writeMascots([futureEntry], in: appSupport.appendingPathComponent("account-a", isDirectory: true))
        try FileManager.default.createDirectory(
            at: appSupport.appendingPathComponent("apps", isDirectory: true),
            withIntermediateDirectories: true
        )

        let keys = try XCTUnwrap(MascotStore.installedMascotFootprint(appSupportDir: appSupport).cacheKeys)

        XCTAssertEqual(keys, Set([
            "https://cdn.example.com/root/idle.mov",
            "https://cdn.example.com/account-a/idle.mov",
            "https://cdn.example.com/account-a/idle.webm",
        ].map { VideoCache.cacheKey(for: URL(string: $0)!) }))
    }

    func testUnreadableMascotsFileSkipsEviction() throws {
        let appSupport = root.appendingPathComponent("app-support", isDirectory: true)
        try writeMascots(
            [savedMascotJSON(hevc: "https://cdn.example.com/root/idle.mov", webm: nil)],
            in: appSupport
        )
        let broken = appSupport.appendingPathComponent("account-b", isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: broken.appendingPathComponent("mascots.json"))

        XCTAssertNil(MascotStore.installedMascotFootprint(appSupportDir: appSupport).cacheKeys)
    }

    private func writeCachedFile(
        for url: URL,
        in cacheDir: URL,
        downloadedDaysAgo days: Double,
        now: Date
    ) throws {
        let file = cacheDir.appendingPathComponent(VideoCache.cacheKey(for: url))
        try Data("video".utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-days * 24 * 60 * 60)],
            ofItemAtPath: file.path
        )
    }

    private func cachedFileExists(for url: URL, in cacheDir: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: cacheDir.appendingPathComponent(VideoCache.cacheKey(for: url)).path
        )
    }

    /// One mascot encoded exactly as `mascots.json` stores it.
    private func savedMascotJSON(hevc: String?, webm: String?) throws -> [String: Any] {
        let mascot = SavedMascot(
            id: UUID(),
            name: "Ko",
            config: MaskoAnimationConfig(
                version: "1",
                name: "Ko",
                initialNode: "idle",
                autoPlay: true,
                nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil)],
                edges: [
                    MaskoAnimationEdge(
                        id: "idle-loop",
                        source: "idle",
                        target: "idle",
                        isLoop: true,
                        duration: 1,
                        conditions: nil,
                        conditionGroups: nil,
                        videos: MaskoAnimationVideos(webm: webm, hevc: hevc),
                        priority: nil,
                        speed: nil,
                        sound: nil,
                        movement: nil
                    ),
                ],
                inputs: nil,
                physics: nil
            ),
            addedAt: Date(),
            templateSlug: "ko",
            listingId: "listing-ko",
            mascotVersion: 3
        )
        let data = try JSONEncoder().encode(mascot)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func writeMascots(_ entries: [[String: Any]], in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: entries)
        try data.write(to: folder.appendingPathComponent("mascots.json"))
    }
}

private struct UnusedVideoDownloader: VideoDownloading {
    func download(
        from url: URL,
        to stagingURL: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> VideoDownloadResponse {
        throw URLError(.unsupportedURL)
    }
}
