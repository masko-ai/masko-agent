import Foundation
import XCTest
@testable import masko

/// Rules of the mascot library: deliveries and their links, installs, the
/// active mascot, downloads, the media cache and the links an agent gives.
@MainActor
final class MascotLibraryPropertyTests: PropertySuite {
    override func setUp() async throws {
        Self.cleanLibrary()
    }

    override func tearDown() async throws {
        Self.cleanLibrary()
    }

    private static func cleanLibrary() {
        UserDefaults.app.removeObject(forKey: "auth_user_id")
        UserDefaults.app.removeObject(forKey: "activeMascotId")
        MascotOverlayPreferences().clearOverlayRestoreState()
        try? FileManager.default.removeItem(at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json"))
    }

    // MARK: - Fixtures

    private static func link(_ g: inout Gen, _ path: String) -> String {
        "https://\(g.pick(["assets.masko.ai", "cdn.example.invalid"]))/\(path)?sig=\(g.identifier(4...12))&exp=\(g.int(1...99_999))"
    }

    /// A config whose every link changes with `seed` while its graph comes
    /// from `graph`.
    private static func config(graph: UInt64, links: UInt64) -> MaskoAnimationConfig {
        var shape = Gen(seed: graph)
        var signer = Gen(seed: links)
        let count = shape.int(1...4)
        let edges = (0..<count).map { index -> MaskoAnimationEdge in
            MaskoAnimationEdge(
                id: "e\(index)", source: "n\(shape.int(0...1))", target: "n\(shape.int(0...1))", isLoop: shape.bool(), duration: Double(shape.int(1...4)),
                conditions: [MaskoAnimationCondition(input: shape.pick(["behavior::working", "action::wave"]), value: .bool(shape.bool()))],
                videos: MaskoAnimationVideos(webm: nil, hevc: Self.link(&signer, "c/\(index).mov")),
                priority: Double(shape.int(0...5)),
                sound: shape.bool(0.4) ? EdgeSound(url: Self.link(&signer, "s/\(index).mp3"), loop: false, volume: 1) : nil
            )
        }
        return MaskoAnimationConfig(
            version: "1", name: "M\(shape.int(0...3))", initialNode: "n0", autoPlay: true,
            nodes: (0...1).map { MaskoAnimationNode(id: "n\($0)", name: "N\($0)", transparentThumbnailUrl: Self.link(&signer, "p/\($0).png")) },
            edges: edges
        )
    }

    // MASCOT-01 (masko-desktop renewed links history): the mascot restarted every time its signed links were renewed.
    func testRenewedLinksKeepTheFingerprintAndAnotherGraphChangesIt() {
        forAll(runs: 300, generate: { g in (graph: g.rng.next(), links: g.rng.next(), otherLinks: g.rng.next(), otherGraph: g.rng.next()) }) { input in
            let first = Self.config(graph: input.graph, links: input.links)
            let renewed = Self.config(graph: input.graph, links: input.otherLinks)
            let other = Self.config(graph: input.otherGraph, links: input.links)
            let fingerprint = try XCTUnwrap(MascotDeliveryFingerprint.of(first))
            try expectEqual(MascotDeliveryFingerprint.of(renewed), fingerprint, "renewed links changed the fingerprint")
            try expectEqual(MascotDeliveryDocument.wrapping(renewed).shape, MascotDeliveryDocument.wrapping(first).shape, "renewed links made another release")
            let sameGraph = try JSONEncoder().encode(MascotConfigUpgrader.upgrade(other).edges.map { [$0.id, $0.source, $0.target, "\($0.isLoop)", "\($0.priority ?? 0)", $0.conditions?.first?.input ?? ""] })
                == JSONEncoder().encode(MascotConfigUpgrader.upgrade(first).edges.map { [$0.id, $0.source, $0.target, "\($0.isLoop)", "\($0.priority ?? 0)", $0.conditions?.first?.input ?? ""] })
            if !sameGraph {
                try expect(MascotDeliveryFingerprint.of(other) != fingerprint, "another graph kept the fingerprint")
            }
        }
    }

    // MASCOT-02 (masko-desktop broken animation history): a missing or broken animation left the mascot stuck.
    func testEveryLinkThePlayerReadsPointsAtALocalFile() {
        forAll(runs: 300, generate: { g -> [String: Any] in
            let edges: [[String: Any]] = (0..<g.int(1...5)).map { index in
                var videos: [String: Any] = [:]
                if g.bool(0.7) { videos["hevc"] = "https://assets.masko.ai/c/\(index).mov?sig=\(g.identifier())" }
                if g.bool(0.5) { videos["av1"] = "https://assets.masko.ai/c/\(index).mp4?sig=\(g.identifier())" }
                if g.bool(0.3) { videos["webm"] = "https://assets.masko.ai/c/\(index).webm" }
                if g.bool(0.3) { videos["variants"] = ["s\(g.int(1...3))": ["hevc": "https://assets.masko.ai/c/\(index)-v.mov", "av1": "https://assets.masko.ai/c/\(index)-v.mp4"]] }
                var edge: [String: Any] = ["id": "e\(index)", "source": "n0", "target": "n0", "isLoop": g.bool(), "videos": videos]
                if g.bool(0.4) { edge["sound"] = ["url": "https://assets.masko.ai/s/\(index).mp3", "volume": 1] }
                return edge
            }
            return ["runtimeGraph": ["initialNode": "n0", "nodes": [["id": "n0", "transparentThumbnailUrl": "https://assets.masko.ai/p.png"]], "edges": edges]]
        }) { root in
            var document = MascotDeliveryDocument(root: root)
            document.localize { url, _ in URL(fileURLWithPath: "/tmp/cache").appendingPathComponent(VideoCache.cacheKey(for: url)) }
            for file in document.mediaFiles {
                try expect(file.url.isFileURL, "\(file.kind) \(file.url) is not local")
            }
        }
    }

    nonisolated private static func answer(canvas: String, release: String, number: Int, av1: Bool) -> Data {
        let videos = av1 ? #"{"av1": "https://cdn.example.invalid/c/rest.mp4"}"# : #"{"hevc": "https://cdn.example.invalid/c/rest.mov"}"#
        return Data("""
        {"data": {"release_id": "\(release)", "number": \(number), "delivery": {
          "deliverySchemaVersion": 1, "playerContract": 1, "requires": [], "target": "apple", "mode": "selected",
          "release": {"id": "sha256:\(release)"},
          "deliveryAccess": {"urlMode": "public", "lastFetchedAt": "2026-11-25T18:00:00.000Z"},
          "runtimeGraph": {"runtimeGraphSchemaVersion": 1, "target": "apple", "version": "\(number)", "name": "Mascot \(canvas)",
            "initialNode": "rest", "autoPlay": true, "nodes": [{"id": "rest", "name": "Rest"}],
            "edges": [{"id": "loop-rest", "source": "rest", "target": "rest", "isLoop": true, "duration": 3, "videos": \(videos)}]}
        }}}
        """.utf8)
    }

    nonisolated private static func publicRelease(canvas: String, release: String, number: Int) throws -> PublicCanvasRelease {
        try PublicCanvasReleaseClient.decode(
            playerData: answer(canvas: canvas, release: release, number: number, av1: true),
            configData: answer(canvas: canvas, release: release, number: number, av1: false),
            canvasId: canvas
        )
    }

    // MASCOT-05 (masko-desktop seeding history): default mascots were seeded several times at launch, giving duplicates.
    func testInstallingTheSameCanvasAnyNumberOfTimesKeepsOneMascotOnItsLatestRelease() throws {
        forAll(runs: 60, generate: { g in g.array(1...8) { g in (canvas: g.int(0...1), release: g.int(1...3), refresh: g.bool(0.3)) } }) { steps in
            Self.cleanLibrary()
            var clock = Date(timeIntervalSince1970: 1_000_000)
            let store = MascotStore(now: { clock })
            var latest: [Int: String] = [:]
            var installedAt: [Int: Date] = [:]
            for step in steps {
                clock = clock.addingTimeInterval(60)
                let canvas = "canvas-\(step.canvas)"
                let release = try Self.publicRelease(canvas: canvas, release: "r\(step.release)", number: step.release)
                if step.refresh, latest[step.canvas] != nil {
                    _ = store.applyPublicReleaseUpdate(release)
                } else {
                    _ = store.installPublicRelease(release)
                }
                let changed = latest[step.canvas] != "r\(step.release)"
                latest[step.canvas] = "r\(step.release)"
                let copies = store.mascots.filter { $0.publicCanvasId == canvas }
                try expectEqual(copies.count, 1, "copies of \(canvas) after \(steps)")
                try expectEqual(copies.first?.publicReleaseId, "r\(step.release)", "release of \(canvas)")
                if changed { installedAt[step.canvas] = clock }
                try expectEqual(copies.first?.versionInstalledAt, installedAt[step.canvas], "a same-release refresh counted as an update")
            }
        }
    }

    // MASCOT-06 (masko-desktop active mascot history): after a sync or a revoked mascot the active id pointed at nothing.
    func testAfterAnyRemovalTheActiveMascotIsNilOrInTheLibrary() throws {
        let appStore = AppStore()
        let overlay = OverlayManager()
        forAll(runs: 60, generate: { g in
            (installs: g.int(0...3), removals: g.array(0...3) { g in g.int(0...3) }, active: g.int(0...4))
        }) { input in
            for mascot in appStore.mascotStore.mascots { appStore.mascotStore.remove(id: mascot.id) }
            for index in 0..<input.installs {
                _ = appStore.mascotStore.installPublicRelease(try Self.publicRelease(canvas: "lib-\(index)", release: "r1", number: 1))
            }
            let ids = appStore.mascotStore.mascots.map(\.id)
            appStore.setActiveMascotId(input.active < ids.count ? ids[input.active] : UUID())
            for removal in input.removals where removal < ids.count {
                appStore.mascotStore.remove(id: ids[removal])
            }
            appStore.reconcileActiveMascotAfterLibrarySync(overlayManager: overlay, activateIfNeeded: false)
            if let active = appStore.activeMascotId {
                try expect(appStore.mascotStore.mascots.contains { $0.id == active && $0.isAllowedLibraryMascot }, "the active mascot \(active) is not in the library")
            }
            if !appStore.mascotStore.mascots.isEmpty { try expect(appStore.activeMascotId != nil, "a library with mascots has no active one") }
        }
        for mascot in appStore.mascotStore.mascots { appStore.mascotStore.remove(id: mascot.id) }
    }

    // MASCOT-03 (masko-desktop startup history): pressing Use while Masko started touched the overlay before it existed.
    func testAPickBeforeStartupOnlyRecordsTheChoice() throws {
        let appStore = AppStore()
        let overlay = OverlayManager()
        try XCTSkipIf(appStore.startupMascotResolved, "startup already ran in this process")
        for index in 0..<3 {
            _ = appStore.mascotStore.installPublicRelease(try Self.publicRelease(canvas: "pick-\(index)", release: "r1", number: 1))
        }
        let ids = appStore.mascotStore.mascots.map(\.id)
        let wasEnabled = overlay.isOverlayEnabled
        forAll(runs: 100, generate: { g in g.array(1...5) { g in g.int(0..<3) } }) { picks in
            for pick in picks { appStore.useMascot(ids[pick], overlayManager: overlay, reason: "property") }
            try expectEqual(appStore.activeMascotId, ids[picks.last!], "the recorded choice")
            try expectEqual(appStore.mascotPickedDuringStartup, ids[picks.last!], "startup will not show the last pick")
            try expect(!overlay.isOverlayActive, "a pick before startup put a mascot on the desk")
            try expectEqual(overlay.isOverlayEnabled, wasEnabled, "a pick before startup switched the overlay")
        }
        for mascot in appStore.mascotStore.mascots { appStore.mascotStore.remove(id: mascot.id) }
    }

    // MASCOT-07 (masko-desktop download history): concurrent downloads of one clip fetched it several times.
    func testConcurrentRequestsForOneClipShareOneFetchAndItsOutcome() async {
        await forAllAsync(runs: 30, generate: { g in (callers: g.int(2...6), firstStatus: g.pick([200, 404])) }) { input in
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("prop-cache-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: directory) }
            let downloader = CountingDownloader(statuses: [input.firstStatus, 200])
            let cache = VideoCache(cacheDir: directory, downloader: downloader, validateVideo: { _ in true }, waitBeforePreloadRetry: { _ in })
            let config = MascotFixtures.config(name: "Shared\(UUID().uuidString.prefix(4))")
            let results = await withTaskGroup(of: VideoCache.InitialLoopPreloadResult.self) { group in
                for _ in 0..<input.callers { group.addTask { await cache.preloadInitialLoop(in: config) } }
                var all: [VideoCache.InitialLoopPreloadResult] = []
                for await result in group { all.append(result) }
                return all
            }
            let firstWave = await downloader.calls
            try expectEqual(Set(results.map { "\($0)" }).count, 1, "callers saw different outcomes: \(results)")
            if input.firstStatus == 200 {
                try expectEqual(firstWave, 1, "fetches for \(input.callers) callers")
            } else {
                try expectEqual(results.first, .failed, "a failed fetch")
                let again = await cache.preloadInitialLoop(in: config)
                let secondWave = await downloader.calls
                try expect(secondWave > firstWave, "the next request after a failure did not fetch")
                try expectEqual(again, .downloaded, "the fetch after a failure")
            }
        }
    }

    private static func writeMascots(_ configs: [[String: Any]], to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: configs.map { ["config": $0] })
        try data.write(to: folder.appendingPathComponent("mascots.json"))
    }

    // MASCOT-08 (masko-desktop cache eviction history): cleanup deleted clips, stills and sounds an installed mascot still used.
    func testEvictionNeverRemovesAFileAnInstalledMascotUses() throws {
        forAll(runs: 60, generate: { g in
            (mascots: g.array(1...3) { g in (folder: g.pick(["", "user-a", "user-b"]), clips: g.int(1...3), sound: g.bool(), still: g.bool()) },
             strays: g.int(0...4), unreadable: g.bool(0.15))
        }) { input in
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("prop-evict-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: base) }
            let support = base.appendingPathComponent("support")
            let cacheDir = base.appendingPathComponent("cache")
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            var used: [URL] = []
            var byFolder: [String: [[String: Any]]] = [:]
            for (index, mascot) in input.mascots.enumerated() {
                let clips = (0..<mascot.clips).map { URL(string: "https://assets.masko.ai/m\(index)/c\($0).mov?sig=x")! }
                let sound = URL(string: "https://assets.masko.ai/m\(index)/s.mp3")!
                let still = URL(string: "https://assets.masko.ai/m\(index)/p.png")!
                used += clips + (mascot.sound ? [sound] : []) + (mascot.still ? [still] : [])
                byFolder[mascot.folder, default: []].append([
                    "edges": clips.map { clip -> [String: Any] in
                        var edge: [String: Any] = ["videos": ["hevc": clip.absoluteString]]
                        if mascot.sound { edge["sound"] = ["url": sound.absoluteString] }
                        return edge
                    },
                    "nodes": mascot.still ? [["transparentThumbnailUrl": still.absoluteString]] : [],
                ])
            }
            for (folder, configs) in byFolder { try Self.writeMascots(configs, to: folder.isEmpty ? support : support.appendingPathComponent(folder)) }
            if input.unreadable {
                try FileManager.default.createDirectory(at: support.appendingPathComponent("user-c/mascots.json"), withIntermediateDirectories: true)
            }
            let strays = (0..<input.strays).map { URL(string: "https://assets.masko.ai/old/\($0).mov")! }
            let old = Date(timeIntervalSinceNow: -90 * 24 * 3_600)
            for url in used + strays {
                let file = cacheDir.appendingPathComponent(VideoCache.cacheKey(for: url))
                FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8), attributes: [.modificationDate: old])
            }
            let footprint = MascotStore.installedMascotFootprint(appSupportDir: support)
            if input.unreadable {
                try expect(footprint.cacheKeys == nil, "an unreadable mascots file still allowed eviction")
                return
            }
            let keys = try XCTUnwrap(footprint.cacheKeys)
            VideoCache(cacheDir: cacheDir, downloader: OfflineVideoDownloader(), validateVideo: { _ in true }).evictStaleFiles(keeping: keys)
            for url in used {
                try expect(FileManager.default.fileExists(atPath: cacheDir.appendingPathComponent(VideoCache.cacheKey(for: url)).path), "\(url) of an installed mascot was evicted")
            }
            for url in strays {
                try expect(!FileManager.default.fileExists(atPath: cacheDir.appendingPathComponent(VideoCache.cacheKey(for: url)).path), "a stale stray \(url) stayed")
            }
        }
    }

    // MASCOT-09 (masko-desktop signed link history): a renewed signature missed the cache and an expired link was used.
    func testSignaturesDoNotChangeTheCacheKeyAndExpiryIsReadInEveryISOForm() {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        forAll(runs: 500, generate: { g in
            (path: "/" + g.identifier() + "/" + g.identifier() + g.pick([".mov", ".mp4", ".png", ""]),
             queryA: g.identifier(), queryB: g.identifier(), signed: g.bool(0.8),
             offset: Double(g.int(-4 * 3_600...4 * 3_600)), fractionalForm: g.bool(), junk: g.bool(0.1))
        }) { input in
            let a = URL(string: "https://assets.masko.ai\(input.path)?X-Amz-Signature=\(input.queryA)&e=1")!
            let b = URL(string: "https://assets.masko.ai\(input.path)?X-Amz-Signature=\(input.queryB)")!
            try expectEqual(VideoCache.cacheKey(for: a), VideoCache.cacheKey(for: b), "a new signature changed the cache key")
            let now = Date(timeIntervalSince1970: 1_800_000_000.25)
            let expiry = now.addingTimeInterval(input.offset)
            let text = input.junk ? "tomorrow" : (input.fractionalForm ? fractional : plain).string(from: expiry)
            let access = MascotDeliveryAccess(urlMode: input.signed ? "signed" : "public", signedUrlExpiresAt: text, lastFetchedAt: "now")
            let window: TimeInterval = 3_600
            // A form without fractions drops up to a second: leave the edge out.
            if input.signed, !input.junk, abs(expiry.timeIntervalSince(now) - window) <= 1 { return }
            let expected = input.signed && (input.junk || expiry.timeIntervalSince(now) <= window)
            let needs = access.needsCredentialRefresh(at: now, safetyWindow: window)
            try expectEqual(needs, expected, "refresh for an expiry at \(input.offset) s written \(text)")
        }
    }

    // MASCOT-10 (masko-desktop link safety history): a mascot link could make the app fetch from any host.
    func testOnlyMaskoHostsAndLoopbackAreFetchedAndPrivateLinksNeedAKey() throws {
        forAll(runs: 500, generate: { g in
            (scheme: g.pick(["https", "http", "ftp", "file"]),
             host: g.pick(["masko.ai", "api.masko.ai", "dev.masko.ai", "evilmasko.ai", "masko.ai.evil.com", "evil.com", "localhost", "127.0.0.1", "masko.ai@evil.com"]),
             kind: g.int(0..<3), key: g.pick(["masko_app_\(g.identifier())", "other_\(g.identifier())", ""]), id: g.identifier(4...12))
        }) { input in
            let path = input.kind == 0 ? "/v1/public/canvases/\(input.id)/delivery" : "/api/v1/canvases/\(input.id)/delivery"
            let query = input.kind == 2 || input.key.isEmpty ? "" : "?key=\(input.key)"
            let raw = "\(input.scheme)://\(input.host)\(path)\(query)"
            let result = MascotReleaseLink.parse(raw)
            guard case let .success(link) = result else { return }
            let host = URLComponents(string: raw)?.host?.lowercased() ?? ""
            let loopback = host == "localhost" || host == "127.0.0.1"
            let masko = input.scheme == "https" && (host == "masko.ai" || host.hasSuffix(".masko.ai"))
            try expect(masko || (loopback && ["http", "https"].contains(input.scheme)), "\(raw) was accepted")
            if case let .appLink(_, url) = link {
                try expect(MascotReleaseLink.appKey(in: url)?.hasPrefix("masko_app_") == true, "a private link without an app key: \(raw)")
            }
        }
        XCTAssertNoThrow(try Self.publicRelease(canvas: "c", release: "r1", number: 1))
        XCTAssertThrowsError(try PublicCanvasReleaseClient.decode(
            playerData: Self.answer(canvas: "c", release: "r1", number: 1, av1: true),
            configData: Self.answer(canvas: "c", release: "r2", number: 1, av1: false),
            canvasId: "c"
        ), "a graph and a config from two releases were combined")
    }
}

/// A downloader that answers each call with the next status and counts calls.
private actor CallCounter {
    var value = 0
    func next() -> Int {
        value += 1
        return value
    }
}

private struct CountingDownloader: VideoDownloading {
    let statuses: [Int]
    private let counter = CallCounter()

    init(statuses: [Int]) { self.statuses = statuses }

    var calls: Int {
        get async { await counter.value }
    }

    func download(from url: URL, to stagingURL: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> VideoDownloadResponse {
        let call = await counter.next()
        try await Task.sleep(nanoseconds: 30_000_000)
        try Data("clip".utf8).write(to: stagingURL, options: .atomic)
        return VideoDownloadResponse(statusCode: statuses[min(call - 1, statuses.count - 1)], fileURL: stagingURL)
    }
}
