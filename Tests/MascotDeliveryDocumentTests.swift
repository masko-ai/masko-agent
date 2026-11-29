import XCTest
@testable import masko

/// The Mac's copy of a release delivery: kept whole, renamed, listed and
/// pointed at the local cache before the player sees it.
@MainActor
final class MascotDeliveryDocumentTests: XCTestCase {
    func testTheConfigResponseKeepsTheWholeDeliveryWithItsIntegers() throws {
        let response = try JSONDecoder().decode(
            OwnerMascotConfigResponse.self,
            from: Data(Self.ownerResponse.utf8)
        )

        let data = try XCTUnwrap(response.delivery?.deliveryJSON)
        let text = String(decoding: data, as: UTF8.self)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let graph = try XCTUnwrap(root["runtimeGraph"] as? [String: Any])
        let edges = try XCTUnwrap(graph["edges"] as? [[String: Any]])

        XCTAssertTrue(text.contains("\"deliverySchemaVersion\":1"), text)
        XCTAssertFalse(text.contains("\"deliverySchemaVersion\":1.0"))
        XCTAssertEqual((root["release"] as? [String: Any])?["id"] as? String, "rel-7")
        XCTAssertEqual(edges.first?["hasAudio"] as? Bool, true)
        XCTAssertEqual(edges.first?["speedInput"] as? String, "music::tempo")
        // The Mac's own model still reads the same delivery.
        XCTAssertEqual(response.playableConfig?.edges.count, 2)
    }

    func testOldInputNamesAreRenamedInTheDeliveryCopy() throws {
        var document = try XCTUnwrap(MascotDeliveryDocument(data: Data(Self.legacyDelivery.utf8)))

        document.applyMacUpgrades()

        XCTAssertEqual(document.readInputNames, [
            "behavior::working",
            "behavior::attention",
            "node::loopCount",
            "node::nodeTime",
            "action::click"
        ])
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: document.data) as? [String: Any])
        let graph = try XCTUnwrap(root["runtimeGraph"] as? [String: Any])
        let inputs = try XCTUnwrap(graph["inputs"] as? [[String: Any]])
        XCTAssertEqual(inputs.compactMap { $0["name"] as? String }, ["behavior::working", "speed"])
        XCTAssertEqual(document.speedInputNames, ["speed"])
    }

    func testAnExactTimeInAPoseMeansAfterThatTime() throws {
        var document = try XCTUnwrap(MascotDeliveryDocument(data: Data(Self.timedDelivery.utf8)))

        document.applyMacUpgrades()

        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: document.data) as? [String: Any])
        let graph = try XCTUnwrap(root["runtimeGraph"] as? [String: Any])
        let edges = try XCTUnwrap(graph["edges"] as? [[String: Any]])
        func ops(_ id: String) -> [String] {
            let edge = edges.first { $0["id"] as? String == id }
            let flat = edge?["conditions"] as? [[String: Any]] ?? []
            let groups = (edge?["conditionGroups"] as? [[[String: Any]]] ?? []).flatMap { $0 }
            return (flat + groups).map { "\($0["input"] as? String ?? "") \($0["op"] as? String ?? "none")" }
        }
        XCTAssertEqual(ops("exact"), ["node::nodeTime >=", "behavior::working =="])
        // No `op` means "==", and the old name is renamed first.
        XCTAssertEqual(ops("no-op"), ["node::nodeTime >="])
        XCTAssertEqual(ops("grouped"), ["node::nodeTime >=", "node::loopCount =="])
        // Every other comparison keeps its meaning.
        XCTAssertEqual(ops("other"), ["node::nodeTime <", "node::nodeTime !="])
        // Whether a start skips its transitions is the app's call, never
        // the graph's: a grab edge gets no such field.
        let text = String(decoding: document.data, as: UTF8.self)
        XCTAssertFalse(text.contains("\"jump\""), text)
        XCTAssertFalse(text.contains("\"instant\""), text)
    }

    func testMediaListsClipsInitialLoopFirstThenStillsAndSounds() throws {
        let document = try XCTUnwrap(MascotDeliveryDocument(data: Data(Self.mediaDelivery.utf8)))

        XCTAssertEqual(document.mediaFiles.map { "\($0.kind.rawValue) \($0.url.lastPathComponent)" }, [
            "video idle-loop.mov",
            // Its other moves and every pose clip, in canvas order.
            "video work-loop.mov",
            "video to-work.mov",
            "video late.mov",
            "image idle.png",
            "sound ding.mp3"
        ])
    }

    func testEveryLinkThePlayerReadsPointsAtTheCache() throws {
        var document = try XCTUnwrap(MascotDeliveryDocument(data: Data(Self.mediaDelivery.utf8)))
        let cache = URL(fileURLWithPath: "/tmp/masko-cache", isDirectory: true)

        document.localize { link, _ in cache.appendingPathComponent(link.lastPathComponent) }

        let text = String(decoding: document.data, as: UTF8.self)
        XCTAssertTrue(text.contains("file:///tmp/masko-cache/idle-loop.mov"))
        XCTAssertTrue(text.contains("file:///tmp/masko-cache/idle.png"))
        XCTAssertTrue(text.contains("file:///tmp/masko-cache/ding.mp3"))
        XCTAssertFalse(text.contains("https://cdn.test/idle-loop.mov"))
        // WebM is for browsers; the Apple player never reads it.
        XCTAssertTrue(text.contains("https://cdn.test/idle-loop.webm"))
    }

    func testAnAV1ClipIsListedCachedAndTimedLikeAnHEVCOne() throws {
        let delivery = """
        {"deliverySchemaVersion":1,"runtimeGraph":{"initialNode":"idle","nodes":[{"id":"idle"}],"edges":[
          {"id":"e1","source":"idle","target":"idle","isLoop":true,"duration":2,
           "videos":{"av1":"https://cdn.test/idle-loop.mp4","variants":{"360":{"av1":"https://cdn.test/idle-loop-360.mp4"}}}},
          {"id":"e2","source":"idle","target":"idle","isLoop":false,"duration":1,
           "videos":{"hevc":"https://cdn.test/old.mov"}}
        ]}}
        """
        var document = try XCTUnwrap(MascotDeliveryDocument(data: Data(delivery.utf8)))

        XCTAssertEqual(document.mediaFiles.map { $0.url.lastPathComponent }, ["idle-loop.mp4", "idle-loop-360.mp4", "old.mov"])
        XCTAssertEqual(document.clipTimingCandidates.map { $0.file.lastPathComponent }, ["idle-loop.mp4", "old.mov"])

        let cache = URL(fileURLWithPath: "/tmp/masko-cache", isDirectory: true)
        document.localize { link, _ in cache.appendingPathComponent(link.lastPathComponent) }
        let text = String(decoding: document.data, as: UTF8.self)
        XCTAssertTrue(text.contains("file:///tmp/masko-cache/idle-loop.mp4"))
        XCTAssertTrue(text.contains("file:///tmp/masko-cache/idle-loop-360.mp4"))
        XCTAssertTrue(text.contains("file:///tmp/masko-cache/old.mov"))
    }

    func testAWrappedConfigIsADeliveryOfTheSameGraph() throws {
        let original = try XCTUnwrap(MascotDeliveryDocument(data: Data(Self.mediaDelivery.utf8)))
        let config = try XCTUnwrap(Self.config(from: Self.mediaDelivery))

        let wrapped = MascotDeliveryDocument.wrapping(config)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: wrapped.data) as? [String: Any])

        XCTAssertTrue(wrapped.isWrapped)
        XCTAssertNil(wrapped.releaseId)
        XCTAssertEqual(root["deliverySchemaVersion"] as? Int, 1)
        XCTAssertEqual(root["requires"] as? [String], ["any-state"])
        XCTAssertEqual(wrapped.mediaFiles, original.mediaFiles)
    }

    func testTheFingerprintIgnoresLinksButNotTheGraph() throws {
        let config = try XCTUnwrap(Self.config(from: Self.mediaDelivery))
        let refreshed = try XCTUnwrap(Self.config(
            from: Self.mediaDelivery.replacingOccurrences(of: ".mov", with: ".mov?sig=fresh")
        ))
        let changed = try XCTUnwrap(Self.config(
            from: Self.mediaDelivery.replacingOccurrences(of: "\"duration\": 1", with: "\"duration\": 2")
        ))

        XCTAssertEqual(MascotDeliveryFingerprint.of(config), MascotDeliveryFingerprint.of(refreshed))
        XCTAssertNotEqual(MascotDeliveryFingerprint.of(config), MascotDeliveryFingerprint.of(changed))
    }

    func testTheLibraryFindsADeliveryByItsConfig() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("deliveries-\(UUID().uuidString)")
        let library = MascotDeliveryLibrary(folder: folder)
        let config = try XCTUnwrap(Self.config(from: Self.mediaDelivery))
        let refreshedConfig = try XCTUnwrap(Self.config(
            from: Self.mediaDelivery.replacingOccurrences(of: ".mov", with: ".mov?sig=fresh")
        ))
        defer { try? FileManager.default.removeItem(at: folder) }

        XCTAssertFalse(library.hasDelivery(for: config))
        library.save(
            delivery: Data(Self.mediaDelivery.utf8),
            for: config,
            source: .marketplace(slug: "ko", listingId: "listing-1")
        )

        let record = try XCTUnwrap(library.record(for: refreshedConfig))
        XCTAssertEqual(record.source, .marketplace(slug: "ko", listingId: "listing-1"))
        XCTAssertEqual(MascotDeliveryDocument(data: record.delivery)?.releaseId, "rel-1")

        let playable = MascotPlayableDelivery.resolve(config, library: library)
        XCTAssertFalse(playable.document.isWrapped)
        XCTAssertEqual(playable.mascotKey, "marketplace:listing-1")
    }

    func testAConfigWithoutAStoredDeliveryIsWrapped() throws {
        let library = MascotDeliveryLibrary(
            folder: FileManager.default.temporaryDirectory.appendingPathComponent("empty-\(UUID().uuidString)")
        )
        let config = try XCTUnwrap(Self.config(from: Self.legacyDelivery))

        let playable = MascotPlayableDelivery.resolve(config, library: library)

        XCTAssertTrue(playable.document.isWrapped)
        XCTAssertNil(playable.source)
        // The saved config was upgraded already; the click rename is the
        // player's own.
        XCTAssertTrue(playable.document.readInputNames.contains("action::click"))
        XCTAssertTrue(playable.document.readInputNames.contains("behavior::working"))
    }

    func testTwoDeliveriesOfOneReleaseHaveTheSameShape() throws {
        let first = try XCTUnwrap(MascotDeliveryDocument(data: Data(Self.mediaDelivery.utf8)))
        let refreshed = try XCTUnwrap(MascotDeliveryDocument(
            data: Data(Self.mediaDelivery.replacingOccurrences(of: ".mov", with: ".mov?sig=fresh").utf8)
        ))
        let otherRelease = try XCTUnwrap(MascotDeliveryDocument(
            data: Data(Self.mediaDelivery.replacingOccurrences(of: "rel-1", with: "rel-2").utf8)
        ))

        XCTAssertEqual(first.shape, refreshed.shape)
        XCTAssertNotEqual(first.shape, otherRelease.shape)
    }

    func testCachedStillsAndSoundsOfInstalledMascotsAreKept() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("support-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = try XCTUnwrap(Self.config(from: Self.mediaDelivery))
        let saved = SavedMascot(id: UUID(), name: "Media", config: config, addedAt: Date())
        try JSONEncoder().encode([saved]).write(to: folder.appendingPathComponent("mascots.json"))

        let keys = try XCTUnwrap(MascotStore.installedMascotFootprint(appSupportDir: folder).cacheKeys)

        for link in ["https://cdn.test/idle.png", "https://cdn.test/ding.mp3", "https://cdn.test/idle-loop.mov"] {
            XCTAssertTrue(keys.contains(VideoCache.cacheKey(for: URL(string: link)!)), link)
        }
        XCTAssertEqual(
            MascotStore.installedMascotFootprint(appSupportDir: folder).fingerprints,
            [MascotDeliveryFingerprint.of(config)!]
        )
    }

    // MARK: - Clip lengths

    func testAClipIsTimedAsTheMacHasAlwaysPlayedIt() {
        // A move listed at 1.2 s whose file lasts 4.04 s: today it plays
        // stretched into 1.2 s.
        let stretched = MascotClipTiming.make(listed: 1.2, speed: nil, real: 4.04)
        XCTAssertEqual(stretched?.duration, 4.04)
        XCTAssertEqual(try XCTUnwrap(stretched?.speed), 4.04 / 1.2, accuracy: 1e-9)
        XCTAssertEqual(4.04 / (stretched?.speed ?? 1), 1.2, accuracy: 1e-9, "on screen as long as today")

        // Within 1 % today plays at rate 1: the file's own length.
        XCTAssertEqual(
            MascotClipTiming.make(listed: 4, speed: nil, real: 4.02),
            MascotClipTiming(duration: 4.02, speed: nil)
        )
        // A canvas speed stays; the duration makes room for the whole file.
        XCTAssertEqual(
            MascotClipTiming.make(listed: 1.2, speed: 2, real: 4.04),
            MascotClipTiming(duration: 4.04, speed: nil)
        )
        // Listed at 0 s, today plays the whole file at rate 1.
        XCTAssertEqual(
            MascotClipTiming.make(listed: 0, speed: nil, real: 3),
            MascotClipTiming(duration: 3, speed: nil)
        )
        XCTAssertNil(MascotClipTiming.make(listed: 4, speed: nil, real: 4))
        XCTAssertNil(MascotClipTiming.make(listed: 4, speed: nil, real: .nan))
    }

    func testThePlayersCopyCarriesTheMeasuredTimingsAndKeepsItsLinksLocal() async throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("lengths-\(UUID().uuidString)")
        let cacheDir = support.appendingPathComponent("videos")
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let cache = VideoCache(cacheDir: cacheDir, downloader: OfflineDownloads(), validateVideo: { _ in true })
        // Lengths measured on an earlier launch.
        let lengths = [
            VideoCache.cacheKey(for: URL(string: "https://cdn.test/to-work.mov")!): 4.04,
            VideoCache.cacheKey(for: URL(string: "https://cdn.test/idle-loop.mov")!): 1.0
        ]
        let store = support.appendingPathComponent("clip-lengths.json")
        try JSONEncoder().encode(lengths).write(to: store)
        let document = try XCTUnwrap(MascotDeliveryDocument(data: Data(Self.mediaDelivery.utf8)))

        let timings = await MascotClipLengths(store: store).timings(for: document, cache: cache)
        let localized = MascotPreparedDelivery.localized(document, timings: timings, cache: cache)

        XCTAssertEqual(Set(timings.keys), ["to-work"], "idle-loop already lasts its listed second")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: localized) as? [String: Any])
        let edges = try XCTUnwrap((root["runtimeGraph"] as? [String: Any])?["edges"] as? [[String: Any]])
        let move = try XCTUnwrap(edges.first { $0["id"] as? String == "to-work" })
        XCTAssertEqual(move["duration"] as? Double, 4.04)
        XCTAssertEqual(try XCTUnwrap(move["speed"] as? Double), 4.04, accuracy: 1e-9)
        XCTAssertTrue((move["videos"] as? [String: Any])?["hevc"] as? String == cache.localFile(
            for: URL(string: "https://cdn.test/to-work.mov")!
        ).absoluteString)
        let loop = try XCTUnwrap(edges.first { $0["id"] as? String == "idle-loop" })
        XCTAssertEqual(loop["duration"] as? Double, 1)
        XCTAssertNil(loop["speed"])

        // A link refresh of the same release gets the same graph.
        let refreshed = try XCTUnwrap(MascotDeliveryDocument(
            data: Data(Self.mediaDelivery.replacingOccurrences(of: ".mov", with: ".mov?sig=fresh").utf8)
        ))
        XCTAssertEqual(MascotPreparedDelivery.localized(refreshed, timings: timings, cache: cache), localized)
    }

    // MARK: - Fixtures

    private struct OfflineDownloads: VideoDownloading {
        func download(
            from url: URL,
            to stagingURL: URL,
            progress: @escaping @Sendable (Int64, Int64?) -> Void
        ) async throws -> VideoDownloadResponse {
            throw URLError(.notConnectedToInternet)
        }
    }

    static func config(from delivery: String) -> MaskoAnimationConfig? {
        struct Envelope: Decodable { let runtimeGraph: MascotRuntimeGraph }
        return try? JSONDecoder().decode(Envelope.self, from: Data(delivery.utf8)).runtimeGraph.toAnimationConfig()
    }

    static let ownerResponse = """
    {
      "resource_kind": "mascot",
      "resource_id": "m-1",
      "resource_version_number": 3,
      "runtime_build_id": "build-1",
      "runtime_content_hash": "hash-1",
      "name": "Voice",
      "delivery": {
        "deliverySchemaVersion": 1,
        "playerContract": 1,
        "requires": [],
        "target": "macos",
        "mode": "selected",
        "release": {"id": "rel-7"},
        "runtimeGraph": {
          "runtimeGraphSchemaVersion": 1,
          "version": "1.0",
          "name": "Voice",
          "initialNode": "idle",
          "autoPlay": true,
          "nodes": [{"id": "idle", "name": "Idle"}, {"id": "dance", "name": "Dance"}],
          "inputs": [{"name": "music::tempo", "type": "number", "default": 1}],
          "edges": [
            {"id": "dance-loop", "source": "dance", "target": "dance", "isLoop": true, "duration": 3,
             "hasAudio": true, "speedInput": "music::tempo", "videos": {"hevc": "https://cdn.test/dance.mov"}},
            {"id": "idle-loop", "source": "idle", "target": "idle", "isLoop": true, "duration": 3,
             "videos": {"hevc": "https://cdn.test/idle.mov"}}
          ]
        }
      }
    }
    """

    static let legacyDelivery = """
    {
      "deliverySchemaVersion": 1,
      "target": "macos",
      "mode": "selected",
      "runtimeGraph": {
        "runtimeGraphSchemaVersion": 1,
        "version": "1.0",
        "name": "Legacy",
        "initialNode": "idle",
        "autoPlay": true,
        "nodes": [{"id": "idle", "name": "Idle"}, {"id": "work", "name": "Work"}],
        "inputs": [
          {"name": "claudeCode::isWorking", "type": "boolean", "default": false},
          {"name": "speed", "type": "number", "default": 1}
        ],
        "edges": [
          {"id": "idle-loop", "source": "idle", "target": "idle", "isLoop": true, "duration": 2,
           "speedInput": "speed", "videos": {"hevc": "https://cdn.test/idle.mov"}},
          {"id": "to-work", "source": "idle", "target": "work", "isLoop": false, "duration": 1,
           "conditions": [{"input": "claudeCode::isWorking"}], "videos": {"hevc": "https://cdn.test/to-work.mov"}},
          {"id": "alert", "source": "*", "target": "work", "isLoop": false, "duration": 0,
           "conditionGroups": [[{"input": "behavior::interact"}], [{"input": "loopCount", "op": ">", "value": 2}]],
           "videos": {}},
          {"id": "back", "source": "work", "target": "idle", "isLoop": false, "duration": 1,
           "conditions": [{"input": "nodeTime", "op": ">=", "value": 4000}],
           "videos": {"hevc": "https://cdn.test/back.mov"}},
          {"id": "poke", "source": "idle", "target": "work", "isLoop": false, "duration": 1,
           "conditions": [{"input": "interactive::clicked"}], "videos": {"hevc": "https://cdn.test/poke.mov"}}
        ]
      }
    }
    """

    static let timedDelivery = """
    {
      "deliverySchemaVersion": 1,
      "target": "macos",
      "mode": "selected",
      "runtimeGraph": {
        "runtimeGraphSchemaVersion": 1,
        "version": "1.0",
        "name": "Timed",
        "initialNode": "idle",
        "autoPlay": true,
        "nodes": [{"id": "idle", "name": "Idle"}, {"id": "cheer", "name": "Cheer"}],
        "edges": [
          {"id": "exact", "source": "cheer", "target": "idle", "isLoop": false, "duration": 1,
           "conditions": [{"input": "node::nodeTime", "op": "==", "value": 3000},
                          {"input": "behavior::working", "op": "==", "value": false}],
           "videos": {"hevc": "https://cdn.test/a.mov"}},
          {"id": "no-op", "source": "cheer", "target": "idle", "isLoop": false, "duration": 1,
           "conditions": [{"input": "nodeTime", "value": 5000}], "videos": {"hevc": "https://cdn.test/b.mov"}},
          {"id": "grouped", "source": "idle", "target": "cheer", "isLoop": false, "duration": 1,
           "conditionGroups": [[{"input": "node::nodeTime", "op": "==", "value": 9000}],
                               [{"input": "node::loopCount", "op": "==", "value": 3}]],
           "videos": {"hevc": "https://cdn.test/c.mov"}},
          {"id": "other", "source": "idle", "target": "cheer", "isLoop": false, "duration": 1,
           "conditions": [{"input": "node::nodeTime", "op": "<", "value": 100},
                          {"input": "node::nodeTime", "op": "!=", "value": 50}],
           "videos": {"hevc": "https://cdn.test/d.mov"}},
          {"id": "grab", "source": "*", "target": "cheer", "isLoop": false, "duration": 1,
           "conditions": [{"input": "behavior::heldContact"}], "videos": {"hevc": "https://cdn.test/e.mov"}}
        ]
      }
    }
    """

    static let mediaDelivery = """
    {
      "deliverySchemaVersion": 1,
      "playerContract": 1,
      "requires": ["any-state"],
      "target": "macos",
      "mode": "selected",
      "release": {"id": "rel-1"},
      "runtimeGraph": {
        "runtimeGraphSchemaVersion": 1,
        "version": "1.0",
        "name": "Media",
        "initialNode": "idle",
        "autoPlay": true,
        "nodes": [
          {"id": "idle", "name": "Idle", "transparentThumbnailUrl": "https://cdn.test/idle.png"},
          {"id": "work", "name": "Work"},
          {"id": "late", "name": "Late"}
        ],
        "inputs": [],
        "edges": [
          {"id": "to-late", "source": "work", "target": "late", "isLoop": false, "duration": 1,
           "videos": {"hevc": "https://cdn.test/late.mov"}},
          {"id": "work-loop", "source": "work", "target": "work", "isLoop": true, "duration": 1,
           "videos": {"hevc": "https://cdn.test/work-loop.mov"}},
          {"id": "to-work", "source": "idle", "target": "work", "isLoop": false, "duration": 1,
           "videos": {"hevc": "https://cdn.test/to-work.mov"},
           "sound": {"url": "https://cdn.test/ding.mp3", "volume": 0.5}},
          {"id": "idle-loop", "source": "idle", "target": "idle", "isLoop": true, "duration": 1,
           "videos": {"hevc": "https://cdn.test/idle-loop.mov", "webm": "https://cdn.test/idle-loop.webm"}},
          {"id": "go-work", "source": "*", "target": "work", "isLoop": false, "duration": 0,
           "conditions": [{"input": "behavior::working"}], "videos": {}}
        ]
      }
    }
    """
}
