import XCTest
@testable import masko

/// Mascots installed from a public release link: the response, the config
/// converted from its runtime graph, saving, pruning, updates and Ko.
final class PublicReleaseMascotTests: XCTestCase {
    private static let canvasId = "11111111-2222-3333-4444-555555555555"

    override func setUp() {
        super.setUp()
        try? FileManager.default.removeItem(at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json"))
        super.tearDown()
    }

    // MARK: - Fixtures

    /// The public route's answer. With `av1`, the first clip has AV1 and
    /// carries it alone, as the server writes `formats=av1`.
    private static func response(releaseId: String = "rel-1", number: Int = 1, av1: Bool) -> Data {
        let restVideos = av1
            ? #"{"av1": "https://assets.masko.ai/c/rest.mp4"}"#
            : #"{"hevc": "https://assets.masko.ai/c/rest.mov"}"#
        let json = """
        {"data": {"release_id": "\(releaseId)", "number": \(number), "delivery": {
          "deliverySchemaVersion": 1, "playerContract": 1, "requires": ["any-state"],
          "target": "apple", "mode": "selected",
          "release": {"id": "sha256:\(releaseId)"},
          "deliveryAccess": {"urlMode": "public", "lastFetchedAt": "2026-11-25T18:00:00.000Z"},
          "runtimeGraph": {
            "runtimeGraphSchemaVersion": 1, "target": "apple",
            "version": "2.1", "name": "Mango (showcase)", "canvasName": "Mango lab",
            "initialNode": "rest", "autoPlay": true,
            "capabilities": {"actions": {"wave": {"name": "Wave", "input": "action::wave"}}},
            "inputs": [{"name": "action::wave", "type": "trigger", "default": false}],
            "nodes": [
              {"id": "rest", "name": "Rest", "transparentThumbnailUrl": "https://assets.masko.ai/c/rest.png", "extra": 1},
              {"id": "wave", "name": "Wave"}
            ],
            "edges": [
              {"id": "loop-rest", "name": "Rest", "source": "rest", "target": "rest", "isLoop": true,
               "duration": 3, "speed": 1.2, "conditions": [], "hasAudio": false, "videos": \(restVideos)},
              {"id": "any-wave", "source": "*", "target": "wave", "isLoop": false, "duration": 1,
               "priority": 2, "conditions": [{"input": "action::wave", "op": "==", "value": true}],
               "videos": {"hevc": "https://assets.masko.ai/c/wave.mov"},
               "sound": {"url": "https://assets.masko.ai/c/wave.mp3", "volume": 0.5, "loop": false}},
              {"id": "wave-rest", "source": "wave", "target": "rest", "isLoop": false, "duration": 1,
               "videos": {"hevc": "https://assets.masko.ai/c/back.mov"}, "sound": {"volume": 1}}
            ]
          }
        }}}
        """
        return Data(json.utf8)
    }

    private static func release(releaseId: String = "rel-1", number: Int = 1) throws -> PublicCanvasRelease {
        try PublicCanvasReleaseClient.decode(
            playerData: response(releaseId: releaseId, number: number, av1: true),
            configData: response(releaseId: releaseId, number: number, av1: false),
            canvasId: canvasId
        )
    }

    private static func publicMascot() -> SavedMascot {
        SavedMascot(
            id: UUID(),
            name: "Mango lab",
            config: MascotFixtures.config(name: "Mango"),
            addedAt: Date(timeIntervalSince1970: 1_700_000_000),
            deliveryAccess: MascotDeliveryAccess(urlMode: "public", signedUrlExpiresAt: nil, lastFetchedAt: "now"),
            publicCanvasId: canvasId,
            publicReleaseId: "rel-1",
            publicReleaseNumber: 1
        )
    }

    // MARK: - Graph to config

    func testTheConfigComesFromTheConfigAnswersRuntimeGraph() throws {
        let config = try Self.release().config
        XCTAssertEqual(config.name, "Mango (showcase)")
        XCTAssertEqual(config.version, "2.1")
        XCTAssertEqual(config.initialNode, "rest")
        XCTAssertEqual(config.edges.map(\.id), ["loop-rest", "any-wave", "wave-rest"])
        XCTAssertEqual(config.edges.map(\.videos.hevc), [
            "https://assets.masko.ai/c/rest.mov",
            "https://assets.masko.ai/c/wave.mov",
            "https://assets.masko.ai/c/back.mov"
        ])
        XCTAssertNil(config.edges[0].videos.webm)
        XCTAssertEqual(config.edges[1].sound?.url, "https://assets.masko.ai/c/wave.mp3")
        XCTAssertEqual(config.edges[1].conditions?.first?.input, "action::wave")
        XCTAssertEqual(config.inputs?.map(\.name), ["action::wave"])
        // A sound without a file plays nothing.
        XCTAssertNil(config.edges[2].sound?.url)
    }

    // MARK: - The public response

    func testThePublicResponseDecodesWithAV1ForThePlayerAndHEVCForTheConfig() throws {
        let release = try Self.release(releaseId: "rel-7", number: 7)
        XCTAssertEqual(release.canvasId, Self.canvasId)
        XCTAssertEqual(release.releaseId, "rel-7")
        XCTAssertEqual(release.number, 7)
        XCTAssertEqual(release.displayName, "Mango lab")
        XCTAssertEqual(release.delivery.deliveryAccess?.urlMode, "public")
        XCTAssertFalse(release.delivery.deliveryAccess?.needsCredentialRefresh() ?? true)
        XCTAssertNotNil(release.delivery.deliveryAccess)

        let document = try XCTUnwrap(MascotDeliveryDocument(data: try XCTUnwrap(release.delivery.deliveryJSON)))
        XCTAssertEqual(document.releaseId, "sha256:rel-7")
        XCTAssertEqual(
            document.mediaFiles.filter { $0.kind == .video }.map(\.url.lastPathComponent).sorted(),
            ["back.mov", "rest.mp4", "wave.mov"]
        )
        XCTAssertEqual(release.config.edges.first?.videos.hevc, "https://assets.masko.ai/c/rest.mov")
    }

    func testTwoAnswersFromTwoReleasesAreRejected() {
        XCTAssertThrowsError(try PublicCanvasReleaseClient.decode(
            playerData: Self.response(releaseId: "rel-2", av1: true),
            configData: Self.response(releaseId: "rel-1", av1: false),
            canvasId: Self.canvasId
        ))
    }

    func testTheLinkAsksForTheAppleTarget() throws {
        let av1 = try XCTUnwrap(PublicCanvasReleaseClient.url(canvasId: "abc", baseURL: "https://masko.ai", av1: true))
        XCTAssertEqual(av1.absoluteString, "https://masko.ai/api/v1/public/canvases/abc/delivery?target=apple&formats=av1&include=motion,motion.timeline")
        let hevc = try XCTUnwrap(PublicCanvasReleaseClient.url(canvasId: "abc", baseURL: "http://localhost:3000", av1: false))
        XCTAssertEqual(hevc.absoluteString, "http://localhost:3000/api/v1/public/canvases/abc/delivery?target=apple&include=motion,motion.timeline")
    }

    // MARK: - Saving

    func testAPublicMascotRoundTripsAndOlderFilesStillDecode() throws {
        let mascot = Self.publicMascot()
        let data = try JSONEncoder().encode([mascot])
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        // No new kind an older build could not decode.
        XCTAssertNil(object[0]["resourceKind"])
        XCTAssertEqual(object[0]["publicCanvasId"] as? String, Self.canvasId)

        let decoded = try XCTUnwrap(try JSONDecoder().decode([SavedMascot].self, from: data).first)
        XCTAssertEqual(decoded.publicCanvasId, Self.canvasId)
        XCTAssertEqual(decoded.publicReleaseId, "rel-1")
        XCTAssertEqual(decoded.publicReleaseNumber, 1)
        XCTAssertTrue(decoded.isPublicReleaseMascot)
        XCTAssertFalse(decoded.isMarketplaceMascot)
        XCTAssertFalse(decoded.isOwnerMascot)
        XCTAssertTrue(decoded.isAllowedLibraryMascot)
        XCTAssertEqual(MascotDeliverySource(decoded), .publicRelease(canvasId: Self.canvasId))

        // A file an older build wrote has none of the public fields.
        var older = object[0]
        older["publicCanvasId"] = nil
        older["publicReleaseId"] = nil
        older["publicReleaseNumber"] = nil
        older["listingId"] = "listing-1"
        older["templateSlug"] = "mango"
        older["resourceKind"] = "marketplace_listing"
        let olderData = try JSONSerialization.data(withJSONObject: [older])
        let olderMascot = try XCTUnwrap(try JSONDecoder().decode([SavedMascot].self, from: olderData).first)
        XCTAssertNil(olderMascot.publicCanvasId)
        XCTAssertFalse(olderMascot.isPublicReleaseMascot)
        XCTAssertTrue(olderMascot.isMarketplaceMascot)
    }

    func testLibraryPruningKeepsAPublicMascot() {
        LocalStorage.save([Self.publicMascot()], to: "mascots.json")
        let store = MascotStore()
        XCTAssertEqual(store.mascots.map(\.publicCanvasId), [Self.canvasId])
    }

    @MainActor
    func testTheDeliverySourceIsSavedAndReadBack() throws {
        let source = try XCTUnwrap(MascotDeliverySource(Self.publicMascot()))
        XCTAssertEqual(source, .publicRelease(canvasId: Self.canvasId))
        XCTAssertEqual(source.mascotKey, "public:\(Self.canvasId)")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("deliveries-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = MascotDeliveryLibrary(folder: folder)
        let release = try Self.release()
        library.save(delivery: try XCTUnwrap(release.delivery.deliveryJSON), for: release.config, source: source)
        let record = try XCTUnwrap(library.record(for: release.config))
        XCTAssertEqual(record.source, .publicRelease(canvasId: Self.canvasId))
        XCTAssertEqual(MascotPlayableDelivery.resolve(release.config, library: library).mascotKey, "public:\(Self.canvasId)")
    }

    // MARK: - Install and update

    func testInstallingTheSameReleaseTwiceKeepsOneMascot() throws {
        let store = MascotStore()
        let first = try XCTUnwrap(store.installPublicRelease(try Self.release()))
        let second = try XCTUnwrap(store.installPublicRelease(try Self.release()))
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(store.mascots.count, 1)
        XCTAssertEqual(first.name, "Mango lab")
        XCTAssertEqual(first.publicReleaseId, "rel-1")
        XCTAssertEqual(first.deliveryAccess?.urlMode, "public")
        XCTAssertNil(first.resourceKind)
        XCTAssertNil(first.listingId)
    }

    func testOnlyANewReleaseIdIsAnUpdate() throws {
        let mascot = Self.publicMascot()
        XCTAssertFalse(MascotStore.shouldApplyPublicReleaseUpdate(local: mascot, fresh: try Self.release(releaseId: "rel-1")))
        XCTAssertTrue(MascotStore.shouldApplyPublicReleaseUpdate(local: mascot, fresh: try Self.release(releaseId: "rel-2")))
    }

    func testTheUpdateCheckMovesAMascotToItsNewReleaseInPlace() async throws {
        let store = MascotStore()
        let installed = try XCTUnwrap(store.installPublicRelease(try Self.release()))

        let same = try Self.release()
        let none = await store.checkPublicReleaseUpdates { _ in .success(same) }
        XCTAssertTrue(none.isEmpty)

        let gone = await store.checkPublicReleaseUpdates { _ in .notFound }
        XCTAssertTrue(gone.isEmpty)
        XCTAssertEqual(store.mascots.count, 1)

        let next = try Self.release(releaseId: "rel-2", number: 2)
        let updates = await store.checkPublicReleaseUpdates { _ in .success(next) }
        XCTAssertEqual(updates.map(\.mascotId), [installed.id])
        XCTAssertEqual(updates.first?.previousNumber, 1)
        XCTAssertEqual(updates.first?.number, 2)
        let saved = try XCTUnwrap(store.publicReleaseMascot(canvasId: Self.canvasId))
        XCTAssertEqual(saved.id, installed.id)
        XCTAssertEqual(saved.publicReleaseId, "rel-2")
        XCTAssertEqual(saved.publicReleaseNumber, 2)
    }

    // MARK: - Identity and analytics

    @MainActor
    func testPublicMascotsReportThePublicReleaseOrigin() {
        let mascot = Self.publicMascot()
        XCTAssertEqual(AppStore.mascotRuntimeSnapshot(for: mascot).origin, "public_release")
        XCTAssertTrue(AppStore.activeMascotLogSummary(mascot).contains("origin=public_release"))
    }

    func testKoIsRecognisedByItsPublicCanvas() {
        XCTAssertTrue(KoMascotIdentity.matches(
            listingId: nil,
            slug: nil,
            publicCanvasId: KoMascotIdentity.productionPublicCanvasId
        ))
        XCTAssertFalse(KoMascotIdentity.matches(listingId: nil, slug: nil, publicCanvasId: Self.canvasId))
    }

    // MARK: - Default mascot

    private final class Calls: @unchecked Sendable {
        var names: [String] = []
    }

    private func service(
        baseURL: String = DefaultMascotService.publicReleaseBaseURL,
        publicOutcome: PublicCanvasReleaseOutcome,
        calls: Calls
    ) -> DefaultMascotService {
        var service = DefaultMascotService(baseURL: baseURL)
        service.fetchPublicRelease = { canvasId, baseURL in
            calls.names.append("public:\(canvasId)@\(baseURL)")
            return publicOutcome
        }
        return service
    }

    func testTheDefaultMascotIsKosPublicRelease() async throws {
        let calls = Calls()
        let result = await service(publicOutcome: .success(try Self.release()), calls: calls).fetchDefaultMascot()
        XCTAssertNotNil(result)
        XCTAssertEqual(calls.names, ["public:\(KoMascotIdentity.productionPublicCanvasId)@https://masko.ai"])
    }

    func testTheDefaultMascotIsReadFromProductionEvenForADevBuild() {
        // Ko's canvas exists only in production; a local server has none.
        XCTAssertEqual(DefaultMascotService().baseURL, "https://masko.ai")
    }

    func testNoMarketplaceFallbackWhenThePublicLinkFails() async {
        for outcome in [PublicCanvasReleaseOutcome.notFound, .other(500), .transport(URLError(.timedOut))] {
            let calls = Calls()
            let result = await service(publicOutcome: outcome, calls: calls).fetchDefaultMascot()
            XCTAssertNil(result)
            XCTAssertEqual(calls.names, ["public:\(KoMascotIdentity.productionPublicCanvasId)@https://masko.ai"])
        }
    }

    // MARK: - Production (one-off)

    /// Reads a real public canvas from production. Off in the normal run;
    /// `MASKO_LIVE_PUBLIC_RELEASE_CHECK=1 swift test --filter testProduction`.
    func testProductionPublicRelease() async throws {
        guard ProcessInfo.processInfo.environment["MASKO_LIVE_PUBLIC_RELEASE_CHECK"] == "1" else {
            throw XCTSkip("network check, run with MASKO_LIVE_PUBLIC_RELEASE_CHECK=1")
        }
        let canvasId = ProcessInfo.processInfo.environment["MASKO_LIVE_PUBLIC_CANVAS_ID"]
            ?? "de515184-e812-409b-8a5e-b47371756c98"
        guard case .success(let release) = await PublicCanvasReleaseClient.fetch(
            canvasId: canvasId,
            baseURL: "https://masko.ai"
        ) else {
            return XCTFail("no public release for \(canvasId)")
        }
        let document = try XCTUnwrap(MascotDeliveryDocument(data: try XCTUnwrap(release.delivery.deliveryJSON)))
        let edges = (document.root["runtimeGraph"] as? [String: Any])?["edges"] as? [[String: Any]] ?? []
        let clipFormats = edges.map { ($0["videos"] as? [String: Any] ?? [:]).keys.sorted() }
        let av1 = clipFormats.filter { $0.contains("av1") }.count
        let hevc = clipFormats.filter { $0.contains("hevc") }.count
        print("[live] canvas=\(canvasId) release=\(release.releaseId) number=\(release.number) name=\(release.displayName)")
        print("[live] urlMode=\(release.delivery.deliveryAccess?.urlMode ?? "nil") player clips=\(edges.count) av1=\(av1) hevc=\(hevc)")
        print("[live] config edges=\(release.config.edges.count) with hevc=\(release.config.edges.filter { $0.videos.hevc != nil }.count) nodes=\(release.config.nodes.count) initial=\(release.config.initialNode)")
        XCTAssertEqual(release.delivery.deliveryAccess?.urlMode, "public")
        // Clips not generated yet carry no file in either delivery; every
        // clip the player can play has its HEVC file in the config.
        XCTAssertEqual(release.config.edges.count, edges.count)
        XCTAssertFalse(release.config.edges.isEmpty)
        XCTAssertEqual(release.config.edges.filter { $0.videos.hevc != nil }.count, av1 + hevc)
        XCTAssertNotNil(release.config.canonicalInitialLoopEdge)
        XCTAssertNotNil(MascotDeliveryFingerprint.of(release.config))
        // The refresh asks production too: a test build's default server is
        // the local one, which has none of production's canvases.
        guard case .success(let refreshed) = await PublicCanvasReleaseClient.fetchPlayerDelivery(
            canvasId: canvasId,
            baseURL: "https://masko.ai"
        ) else {
            return XCTFail("the link refresh found no delivery")
        }
        XCTAssertEqual(MascotDeliveryDocument(data: refreshed)?.releaseId, document.releaseId)
    }
}
