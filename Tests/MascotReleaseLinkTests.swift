import XCTest
@testable import masko

/// What `add_mascot` accepts as a link, how a private app link is fetched,
/// and how a mascot from one keeps its signed links fresh.
final class MascotReleaseLinkTests: XCTestCase {
    private static let canvasId = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
    private static let appLink = "https://api.masko.ai/v1/canvases/\(canvasId)/delivery?key=masko_app_secret"
    private static let installToken = "mai_" + String(repeating: "a", count: 43)

    override func setUp() {
        super.setUp()
        try? FileManager.default.removeItem(at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json"))
        StubDeliveryProtocol.reset()
        AgentInstallToken.useForTesting(Self.installToken)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json"))
        StubDeliveryProtocol.reset()
        AgentInstallToken.useForTesting(nil)
        super.tearDown()
    }

    // MARK: - Parsing

    func testABareCanvasIdIsPublic() {
        XCTAssertEqual(try MascotReleaseLink.parse("  \(Self.canvasId)\n").get(), .publicCanvas(canvasId: Self.canvasId))
    }

    func testPublicLinksOnBothHosts() {
        for link in [
            "https://masko.ai/api/v1/public/canvases/\(Self.canvasId)/delivery",
            "https://api.masko.ai/v1/public/canvases/\(Self.canvasId)/delivery?target=web&formats=av1",
        ] {
            XCTAssertEqual(try MascotReleaseLink.parse(link).get(), .publicCanvas(canvasId: Self.canvasId), link)
        }
    }

    func testAPrivateAppLinkKeepsItsKeyAndDropsTargetAndFormats() throws {
        let parsed = try MascotReleaseLink.parse(Self.appLink + "&target=web&formats=av1#top").get()
        guard case let .appLink(canvasId, link) = parsed else { return XCTFail("\(parsed)") }
        XCTAssertEqual(canvasId, Self.canvasId)
        XCTAssertEqual(link.absoluteString, Self.appLink)
        XCTAssertEqual(parsed.canvasId, Self.canvasId)
    }

    func testAPrivateLinkWithoutAnAppKeyIsRefused() {
        XCTAssertEqual(MascotReleaseLink.parse("https://masko.ai/api/v1/canvases/\(Self.canvasId)/delivery"), .failure(.missingKey))
        // An account key is never taken from a link.
        XCTAssertEqual(
            MascotReleaseLink.parse("https://masko.ai/api/v1/canvases/\(Self.canvasId)/delivery?key=masko_live_x"),
            .failure(.missingKey)
        )
    }

    func testOnlyMaskoHostsAndLoopbackAreFetched() {
        XCTAssertEqual(
            MascotReleaseLink.parse("https://evil.example/v1/public/canvases/\(Self.canvasId)/delivery"),
            .failure(.hostNotAllowed("evil.example"))
        )
        XCTAssertEqual(
            MascotReleaseLink.parse("https://masko.ai.evil.example/v1/public/canvases/c/delivery"),
            .failure(.hostNotAllowed("masko.ai.evil.example"))
        )
        XCTAssertEqual(
            MascotReleaseLink.parse("http://masko.ai/api/v1/public/canvases/c/delivery"),
            .failure(.hostNotAllowed("masko.ai"))
        )
        XCTAssertEqual(
            try MascotReleaseLink.parse("http://localhost:3000/api/v1/public/canvases/c-1/delivery").get(),
            .publicCanvas(canvasId: "c-1")
        )
    }

    func testOtherShapesAreNotDeliveryLinks() {
        XCTAssertEqual(MascotReleaseLink.parse(""), .failure(.empty))
        XCTAssertEqual(MascotReleaseLink.parse("https://masko.ai/canvas/\(Self.canvasId)"), .failure(.notADeliveryLink))
        XCTAssertEqual(MascotReleaseLink.parse("https://masko.ai/api/v1/canvases/\(Self.canvasId)/releases/r/delivery?key=masko_app_x"), .failure(.notADeliveryLink))
        XCTAssertEqual(MascotReleaseLink.parse("Ko the mascot"), .failure(.notALink))
    }

    func testTheFetchedLinksAddTheAppleTargetAndAV1ForThePlayer() throws {
        let link = try XCTUnwrap(URL(string: Self.appLink))
        let player = try XCTUnwrap(MascotReleaseLink.deliveryURL(appLink: link, av1: true))
        let config = try XCTUnwrap(MascotReleaseLink.deliveryURL(appLink: link, av1: false))
        XCTAssertEqual(player.absoluteString, Self.appLink + "&target=apple&formats=av1&include=motion,motion.timeline")
        XCTAssertEqual(config.absoluteString, Self.appLink + "&target=apple&include=motion,motion.timeline")
    }

    // MARK: - Fetching and installing

    private static func response(releaseId: String, av1: Bool, expiresAt: String) -> Data {
        let videos = av1 ? #"{"av1": "https://assets.masko.ai/s/rest.mp4?sig=1"}"# : #"{"hevc": "https://assets.masko.ai/s/rest.mov?sig=1"}"#
        return Data("""
        {"data": {"release_id": "\(releaseId)", "number": 3, "delivery": {
          "deliverySchemaVersion": 1, "playerContract": 1, "requires": [],
          "target": "apple", "mode": "selected", "release": {"id": "sha256:\(releaseId)"},
          "deliveryAccess": {"urlMode": "signed", "signedUrlExpiresAt": "\(expiresAt)", "lastFetchedAt": "2026-11-26T10:00:00.000Z"},
          "runtimeGraph": {
            "runtimeGraphSchemaVersion": 1, "target": "apple", "version": "1", "name": "Pip", "canvasName": "Pip app",
            "initialNode": "rest", "autoPlay": true, "inputs": [],
            "nodes": [{"id": "rest", "name": "Rest"}],
            "edges": [{"id": "loop", "source": "rest", "target": "rest", "isLoop": true, "duration": 2,
                       "conditions": [], "videos": \(videos)}]
          }
        }}}
        """.utf8)
    }

    private func stubbedSession(releaseId: String = "rel-a", expiresAt: String = "2099-01-01T00:00:00.000Z") -> URLSession {
        StubDeliveryProtocol.answer = { url in
            let av1 = url.query?.contains("formats=av1") == true
            return (200, Self.response(releaseId: releaseId, av1: av1, expiresAt: expiresAt))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDeliveryProtocol.self]
        return URLSession(configuration: configuration)
    }

    func testAnAppLinkIsReadFromTheLinkItselfWithItsKey() async throws {
        let link = try XCTUnwrap(URL(string: Self.appLink))
        let outcome = await PublicCanvasReleaseClient.fetch(appLink: link, canvasId: Self.canvasId, session: stubbedSession())
        guard case let .success(release) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(release.appLink, link)
        XCTAssertEqual(release.releaseId, "rel-a")
        XCTAssertEqual(release.displayName, "Pip app")
        XCTAssertEqual(release.delivery.deliveryAccess?.urlMode, "signed")
        // Through Masko Agent's own route, key kept, install token in a header.
        let requested = StubDeliveryProtocol.requested.map(\.absoluteString)
            .filter { $0.contains("/delivery") }.sorted()
        let agent = "https://masko.ai/api/agent/mascots/\(Self.canvasId)/delivery?key=masko_app_secret&target=apple"
        XCTAssertEqual(requested, [agent + "&formats=av1&include=motion,motion.timeline", agent + "&include=motion,motion.timeline"])
        XCTAssertTrue(StubDeliveryProtocol.authorizationHeaders.allSatisfy { $0 == nil })
    }

    /// Every mascot comes through Masko Agent's route with the install
    /// token: a server without that route gives no mascot, and the
    /// release's own tokenless link is never asked.
    func testAServerWithoutTheAgentRouteGivesNoMascot() async throws {
        let session = stubbedSession()
        let delivered = StubDeliveryProtocol.answer
        StubDeliveryProtocol.answer = { url in
            url.path.hasPrefix("/api/agent/") ? (404, Data("<html>404</html>".utf8)) : delivered(url)
        }
        let link = try XCTUnwrap(URL(string: Self.appLink))
        let outcome = await PublicCanvasReleaseClient.fetch(appLink: link, canvasId: Self.canvasId, session: session)
        if case .success = outcome { return XCTFail("a mascot without the install token route") }
        let requested = StubDeliveryProtocol.requested.map(\.absoluteString)
        XCTAssertTrue(requested.allSatisfy { $0.contains("/api/agent/") }, "\(requested)")
        XCTAssertTrue(StubDeliveryProtocol.installHeaders.allSatisfy { $0 == Self.installToken })
    }

    /// Mascots made with mcp.masko.ai are released in production, so a
    /// public link is read from masko.ai also by a dev build, whose
    /// `Constants.maskoBaseURL` is a local server. Found by adding Ko's
    /// public link to the running dev app.
    func testAPublicLinkIsReadFromMaskoAIEvenInADevBuild() async throws {
        let link = try MascotReleaseLink.parse(
            "https://api.masko.ai/v1/public/canvases/\(Self.canvasId)/delivery"
        ).get()
        let outcome = await PublicCanvasReleaseClient.fetch(link: link, session: stubbedSession())
        guard case .success = outcome else { return XCTFail("\(outcome)") }
        let base = "https://masko.ai/api/agent/mascots/\(Self.canvasId)/delivery?target=apple"
        XCTAssertEqual(
            StubDeliveryProtocol.requested.map(\.absoluteString).filter { $0.contains("/delivery") }.sorted(),
            [base + "&formats=av1&include=motion,motion.timeline", base + "&include=motion,motion.timeline"]
        )
        XCTAssertTrue(StubDeliveryProtocol.authorizationHeaders.allSatisfy { $0 == nil })
    }

    func testARefusedKeyIsReported() async throws {
        StubDeliveryProtocol.answer = { _ in (401, Data(#"{"error":"Invalid API key"}"#.utf8)) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDeliveryProtocol.self]
        let outcome = await PublicCanvasReleaseClient.fetch(
            appLink: try XCTUnwrap(URL(string: Self.appLink)),
            canvasId: Self.canvasId,
            session: URLSession(configuration: configuration)
        )
        guard case .other(401) = outcome else { return XCTFail("\(outcome)") }
    }

    func testAMascotFromAnAppLinkKeepsTheLinkAndRefetchesFromIt() async throws {
        let link = try XCTUnwrap(URL(string: Self.appLink))
        guard case let .success(release) = await PublicCanvasReleaseClient.fetch(
            appLink: link, canvasId: Self.canvasId, session: stubbedSession()
        ) else { return XCTFail("fetch failed") }

        let store = MascotStore()
        let mascot = try XCTUnwrap(store.installPublicRelease(release))
        XCTAssertEqual(mascot.appDeliveryLink, Self.appLink)
        XCTAssertEqual(mascot.publicCanvasId, Self.canvasId)
        XCTAssertEqual(MascotDeliverySource(mascot), .appLink(canvasId: Self.canvasId, link: Self.appLink))
        XCTAssertEqual(MascotDeliverySource(mascot)?.mascotKey, "public:\(Self.canvasId)")
        XCTAssertEqual(MascotStore.deliverySource(for: release), .appLink(canvasId: Self.canvasId, link: Self.appLink))

        // The update poll hands the saved mascot (and so its link) to the fetch.
        var fetchedLinks: [String?] = []
        let none = await store.checkPublicReleaseUpdates { saved in
            fetchedLinks.append(saved.appDeliveryLink)
            return .success(release)
        }
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(fetchedLinks, [Self.appLink])

        // The same canvas added again from its public link follows that link.
        var publicRelease = release
        publicRelease.appLink = nil
        let moved = try XCTUnwrap(store.installPublicRelease(publicRelease))
        XCTAssertEqual(moved.id, mascot.id)
        XCTAssertNil(moved.appDeliveryLink)
        XCTAssertEqual(store.mascots.count, 1)
    }

    func testSignedLinksAboutToExpireAreRenewedWithTheSameRelease() async throws {
        let link = try XCTUnwrap(URL(string: Self.appLink))
        guard case let .success(expiring) = await PublicCanvasReleaseClient.fetch(
            appLink: link, canvasId: Self.canvasId, session: stubbedSession(expiresAt: "2020-01-01T00:00:00.000Z")
        ) else { return XCTFail("fetch failed") }
        let store = MascotStore()
        let mascot = try XCTUnwrap(store.installPublicRelease(expiring))
        let installedAt = mascot.versionInstalledAt

        guard case let .success(fresh) = await PublicCanvasReleaseClient.fetch(
            appLink: link, canvasId: Self.canvasId, session: stubbedSession()
        ) else { return XCTFail("fetch failed") }
        XCTAssertTrue(MascotStore.shouldApplyPublicReleaseUpdate(local: mascot, fresh: fresh))
        let updates = await store.checkPublicReleaseUpdates { _ in .success(fresh) }
        XCTAssertEqual(updates.map(\.mascotId), [mascot.id])
        let saved = try XCTUnwrap(store.publicReleaseMascot(canvasId: Self.canvasId))
        XCTAssertEqual(saved.deliveryAccess?.signedUrlExpiresAt, "2099-01-01T00:00:00.000Z")
        XCTAssertEqual(saved.publicReleaseId, "rel-a")
        // A link refresh is not a new install.
        XCTAssertEqual(saved.versionInstalledAt, installedAt)
        XCTAssertFalse(MascotStore.shouldApplyPublicReleaseUpdate(local: saved, fresh: fresh))
    }
}

/// Answers delivery requests from a closure and records them.
final class StubDeliveryProtocol: URLProtocol {
    nonisolated(unsafe) static var answer: (URL) -> (Int, Data) = { _ in (404, Data()) }
    nonisolated(unsafe) static var requested: [URL] = []
    nonisolated(unsafe) static var authorizationHeaders: [String?] = []
    nonisolated(unsafe) static var installHeaders: [String?] = []
    private static let lock = NSLock()

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        answer = { _ in (404, Data()) }
        requested = []
        authorizationHeaders = []
        installHeaders = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.lock()
        Self.requested.append(url)
        Self.authorizationHeaders.append(request.value(forHTTPHeaderField: "Authorization"))
        Self.installHeaders.append(request.value(forHTTPHeaderField: AgentInstallToken.header))
        let (status, body) = Self.answer(url)
        Self.lock.unlock()
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    func testTheClaimCodeIsUsedOnceAndNeverKept() throws {
        let code = "mac_" + String(repeating: "a", count: 43)
        let raw = "https://api.masko.ai/v1/canvases/f36efce1-1206-4ca0-b6e1-4fce21cfd095/delivery?key=masko_app_x&target=apple&claim=\(code)"
        XCTAssertEqual(MascotReleaseLink.claimCode(in: raw), code)
        guard case let .success(.appLink(_, link)) = MascotReleaseLink.parse(raw) else {
            return XCTFail("expected an app link")
        }
        XCTAssertFalse(link.absoluteString.contains("claim"))
        XCTAssertNil(MascotReleaseLink.claimCode(in: "https://api.masko.ai/v1/canvases/x/delivery?key=masko_app_x&claim=oops"))
    }

    func testMaskoAgentDownloadsThroughItsOwnRoute() {
        XCTAssertEqual(
            MascotReleaseLink.agentDeliveryURL(canvasId: "abc", key: nil, av1: true, baseURL: "https://masko.ai")?.absoluteString,
            "https://masko.ai/api/agent/mascots/abc/delivery?target=apple&formats=av1"
        )
        XCTAssertEqual(
            MascotReleaseLink.agentDeliveryURL(canvasId: "abc", key: "masko_app_x", av1: false, baseURL: "https://masko.ai")?.absoluteString,
            "https://masko.ai/api/agent/mascots/abc/delivery?key=masko_app_x&target=apple"
        )
        let appLink = URL(string: "https://api.masko.ai/v1/canvases/abc/delivery?key=masko_app_x")!
        XCTAssertEqual(MascotReleaseLink.canvasId(inAppLink: appLink), "abc")
        XCTAssertEqual(MascotReleaseLink.appKey(in: appLink), "masko_app_x")
    }
}

final class MascotWalkTravelTests: XCTestCase {
    private func edge(travel: [MascotMotionTimeline.Travel]?, speed: Double? = nil) throws -> MaskoAnimationEdge {
        let speedJSON: String = speed.map { String($0) } ?? "null"
        let json: String = "{\"id\":\"walk\",\"source\":\"walk\",\"target\":\"walk\",\"isLoop\":true,\"duration\":4,\"videos\":{},\"speed\":" + speedJSON + "}"
        var edge = try JSONDecoder().decode(MaskoAnimationEdge.self, from: Data(json.utf8))
        if let travel { edge.motionTimeline = MascotMotionTimeline(travel: travel, moments: nil, facing: nil) }
        return edge
    }

    func testAWalkLoopMovesTheWindowByItsTravel() throws {
        let walk = try edge(travel: [.init(t: 0, x: 0), .init(t: 2, x: 0.3), .init(t: 4, x: 0.6)])
        let keyframes = try XCTUnwrap(walk.effectiveMovement?.keyframes)
        XCTAssertEqual(keyframes.map(\.t), [0, 2, 4])
        XCTAssertEqual(keyframes.map(\.x), [0, 0.3, 0.6])
        XCTAssertEqual(walk.travelPerPlay, 0.6, accuracy: 1e-9)
    }

    func testAFasterClipWalksInLessTime() throws {
        let walk = try edge(travel: [.init(t: 0, x: 0), .init(t: 4, x: 0.6)], speed: 2)
        XCTAssertEqual(walk.effectiveMovement?.keyframes?.map(\.t), [0, 2])
    }

    func testATempoTimesTheTravelToThePlayingClip() throws {
        // A 4 s walk played at 3x: the same travel in a third of the time, so
        // the window keeps pace with the feet instead of catching up per loop.
        let walk = try edge(travel: [.init(t: 0, x: 0), .init(t: 2, x: 0.3), .init(t: 4, x: 0.6)])
        let keyframes = try XCTUnwrap(walk.movement(playingAt: 3)?.keyframes)
        XCTAssertEqual(keyframes.map(\.t), [0, 2.0 / 3, 4.0 / 3])
        XCTAssertEqual(keyframes.map(\.x), [0, 0.3, 0.6])
    }

    func testAClipWithoutTravelDoesNotMove() throws {
        XCTAssertNil(try edge(travel: nil).effectiveMovement)
        XCTAssertEqual(try edge(travel: nil).travelPerPlay, 0)
    }
}
