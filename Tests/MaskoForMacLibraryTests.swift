import XCTest
@testable import masko

final class MaskoForMacLibraryTests: XCTestCase {
    private var root: URL!
    private var suiteName: String!
    private var settings: UserDefaults!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-for-mac-library-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "masko-for-mac-library-tests-\(UUID().uuidString)"
        settings = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        settings.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private var library: MaskoForMacLibrary {
        MaskoForMacLibrary(
            supportDirectory: root.appendingPathComponent("support", isDirectory: true),
            clipDirectory: root.appendingPathComponent("clips", isDirectory: true),
            settings: settings
        )
    }

    private func mascot(_ name: String, clip: String, addedAt: TimeInterval = 1_700_000_000) -> SavedMascot {
        SavedMascot(
            id: UUID(),
            name: name,
            config: MaskoAnimationConfig(
                version: "1",
                name: name,
                initialNode: "idle",
                autoPlay: true,
                nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil)],
                edges: [
                    MaskoAnimationEdge(
                        id: "idle-loop", source: "idle", target: "idle", isLoop: true, duration: 1,
                        videos: MaskoAnimationVideos(webm: nil, hevc: "https://clips.example/\(clip).mov?signature=old")
                    ),
                ]
            ),
            addedAt: Date(timeIntervalSince1970: addedAt),
            resourceKind: .mascot,
            resourceId: "resource-\(name)"
        )
    }

    private func save(_ mascots: [SavedMascot], account: String?) throws {
        var folder = library.supportDirectory
        if let account { folder.appendPathComponent(account, isDirectory: true) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(mascots).write(to: folder.appendingPathComponent("mascots.json"))
    }

    // MARK: - Which mascots move over

    func testPlainKoStaysBehindButARenamedKoMovesOver() {
        let listingKo = MascotFixtures.marketplaceMascot(
            name: "Ko (幸)", listingId: KoMascotIdentity.productionListingId, slug: "ko"
        )
        let libraryKo = MascotFixtures.ownerMascot(
            name: "Ko (幸)", resourceId: "ko-copy", sourceListingId: KoMascotIdentity.productionListingId
        )
        let pirate = MascotFixtures.ownerMascot(
            name: "Pirate", resourceId: "pirate", sourceListingId: KoMascotIdentity.productionListingId
        )
        let foxy = MascotFixtures.marketplaceMascot(name: "Foxy", listingId: "foxy-listing", slug: "foxy")

        let moved = MaskoForMacLibrary.selection(from: [listingKo, libraryKo, pirate, foxy], activeId: nil)

        XCTAssertEqual(Set(moved.map(\.name)), ["Pirate", "Foxy"])
    }

    func testAKoWithAnimationsItsOwnerAddedMovesOverEvenNamedKo() {
        func ko(animations: Int) -> SavedMascot {
            var saved = MascotFixtures.ownerMascot(
                name: "Ko (幸)", resourceId: "ko-\(animations)",
                sourceListingId: KoMascotIdentity.productionListingId
            )
            let loop = saved.config.edges[0]
            saved.config = MaskoAnimationConfig(
                version: "1", name: saved.name, initialNode: saved.config.initialNode, autoPlay: true,
                nodes: saved.config.nodes,
                edges: (0..<animations).map {
                    MaskoAnimationEdge(
                        id: "edge-\($0)", source: loop.source, target: loop.target,
                        isLoop: true, duration: 1, videos: loop.videos
                    )
                }
            )
            return saved
        }

        XCTAssertTrue(MaskoForMacLibrary.isPlainKo(ko(animations: MaskoForMacLibrary.stockKoAnimations)))
        XCTAssertFalse(MaskoForMacLibrary.isPlainKo(ko(animations: MaskoForMacLibrary.stockKoAnimations + 1)))
    }

    func testReadsTheHandoverMaskoForMacLeft() throws {
        XCTAssertNil(library.readHandover(), "no hand-over: this person was not switched")
        try FileManager.default.createDirectory(at: library.supportDirectory, withIntermediateDirectories: true)
        try Data(#"{"agents":["claude-code","codex"],"version":"0.41.0"}"#.utf8)
            .write(to: library.supportDirectory.appendingPathComponent("handover.json"))

        XCTAssertEqual(library.readHandover(), MaskoForMacLibrary.Handover(agents: ["claude-code", "codex"]))
    }

    func testReadsTheSessionsMaskoForMacLeftOpen() throws {
        XCTAssertEqual(library.readOpenSessions().count, 0, "nothing saved")
        // Saved by Masko for Mac: its format has no title and no Claude app id.
        let saved = #"""
        [{"id":"open-1","status":"active","phase":"running","eventCount":12,"startedAt":817308329.9,"lastEventAt":817319396.6,
          "agentSource":"claudeCode","activeSubagentCount":0,"projectDir":"/tmp/app","projectName":"app","terminalPid":940,
          "transcriptPath":"/Users/me/.claude/projects/-tmp-app/open-1.jsonl"},
         {"id":"closed-1","status":"ended","phase":"idle","eventCount":3,"startedAt":817300000.0,"lastEventAt":817300100.0,
          "agentSource":"claudeCode","activeSubagentCount":0}]
        """#
        settings.set("account-1", forKey: "auth_user_id")
        let folder = library.supportDirectory.appendingPathComponent("account-1", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(saved.utf8).write(to: folder.appendingPathComponent("sessions.json"))

        let open = library.readOpenSessions()

        XCTAssertEqual(open.map(\.id), ["open-1"], "only the sessions still open")
        XCTAssertEqual(open.first?.terminalPid, 940)
        XCTAssertEqual(open.first?.projectName, "app")
    }

    func testTheMascotOnScreenComesFirstThenTheMostRecent() {
        let old = mascot("Old", clip: "old", addedAt: 100)
        let recent = mascot("Recent", clip: "recent", addedAt: 300)
        let onScreen = mascot("OnScreen", clip: "on-screen", addedAt: 200)

        let moved = MaskoForMacLibrary.selection(from: [old, recent, onScreen], activeId: onScreen.id)

        XCTAssertEqual(moved.map(\.name), ["OnScreen", "Recent", "Old"])
    }

    func testALargeLibraryIsCutToTheLimitAndKeepsTheMascotOnScreen() {
        let many = (0..<30).map { mascot("M\($0)", clip: "m\($0)", addedAt: TimeInterval($0)) }

        let moved = MaskoForMacLibrary.selection(from: many, activeId: many[0].id)

        XCTAssertEqual(moved.count, MaskoForMacLibrary.limit)
        XCTAssertEqual(moved.first?.id, many[0].id)
    }

    // MARK: - Reading Masko for Mac's files

    func testReadsTheSignedInAccountsLibraryAndItsMascotOnScreen() throws {
        let foxy = mascot("Foxy", clip: "foxy")
        let account = "70f6fd81-2b6e-42ff-893e-aafde693cabe"
        try save([foxy], account: account)
        try save([mascot("Other", clip: "other")], account: nil)
        settings.set(account, forKey: "auth_user_id")
        settings.set(foxy.id.uuidString, forKey: "activeMascotId.\(account)")

        let found = try XCTUnwrap(library.read())

        XCTAssertEqual(found.mascots.map(\.name), ["Foxy"])
        XCTAssertEqual(found.activeMascotId, foxy.id)
    }

    func testAnExpiredSignInStillFindsTheLastAccountsMascots() throws {
        let older = "11111111-1111-4111-8111-111111111111"
        let last = "22222222-2222-4222-8222-222222222222"
        let foxy = mascot("Foxy", clip: "foxy")
        try save([mascot("Old", clip: "old")], account: older)
        try save([foxy], account: last)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -86_400)],
            ofItemAtPath: library.supportDirectory.appendingPathComponent("\(older)/mascots.json").path
        )
        settings.set(foxy.id.uuidString, forKey: "activeMascotId.\(last)")

        let found = try XCTUnwrap(library.read())

        XCTAssertEqual(found.mascots.map(\.name), ["Foxy"])
        XCTAssertEqual(found.activeMascotId, foxy.id)
    }

    func testSignedOutReadsTheRootLibrary() throws {
        try save([mascot("Other", clip: "other")], account: nil)

        XCTAssertEqual(library.read()?.mascots.map(\.name), ["Other"])
    }

    func testAnActiveKoIsNotReportedAsTheMascotOnScreen() throws {
        let ko = MascotFixtures.marketplaceMascot(
            name: "Ko (幸)", listingId: KoMascotIdentity.productionListingId, slug: "ko"
        )
        try save([ko, mascot("Foxy", clip: "foxy")], account: nil)
        settings.set(ko.id.uuidString, forKey: "activeMascotId")

        let found = try XCTUnwrap(library.read())

        XCTAssertEqual(found.mascots.map(\.name), ["Foxy"])
        XCTAssertNil(found.activeMascotId)
    }

    func testNoMaskoForMacMeansNothingToRead() {
        XCTAssertNil(library.read())
    }

    // MARK: - Clips

    func testCopiesTheClipsThatWereOnThisMacAndCountsTheMissingOnes() throws {
        let cached = mascot("Cached", clip: "cached")
        let neverDownloaded = mascot("Missing", clip: "missing")
        try FileManager.default.createDirectory(at: library.clipDirectory, withIntermediateDirectories: true)
        let key = VideoCache.cacheKey(for: URL(string: "https://clips.example/cached.mov")!)
        try Data("clip".utf8).write(to: library.clipDirectory.appendingPathComponent(key))
        let destination = root.appendingPathComponent("agent-clips", isDirectory: true)

        let first = library.copyClips(of: [cached, neverDownloaded], into: destination)
        let again = library.copyClips(of: [cached, neverDownloaded], into: destination)

        XCTAssertEqual(first.present, 1)
        XCTAssertEqual(first.missing, 1)
        XCTAssertEqual(again.present, 1, "a clip already copied is kept, not copied twice")
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(key)), Data("clip".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.clipDirectory.appendingPathComponent(key).path),
                      "Masko for Mac keeps its own file")
    }

    func testAMascotWithNoClipOnThisMacStaysBehind() throws {
        let played = mascot("Played", clip: "played")
        let neverShown = mascot("NeverShown", clip: "never-shown")
        try FileManager.default.createDirectory(at: library.clipDirectory, withIntermediateDirectories: true)
        let key = VideoCache.cacheKey(for: URL(string: "https://clips.example/played.mov")!)
        try Data("clip".utf8).write(to: library.clipDirectory.appendingPathComponent(key))

        let copied = library.copyPlayable(
            [played, neverShown],
            into: root.appendingPathComponent("agent-clips", isDirectory: true)
        )

        XCTAssertEqual(copied.mascots.map(\.name), ["Played"])
        XCTAssertEqual(copied.present, 1)
        XCTAssertEqual(copied.missing, 0)
    }

    // MARK: - Joining Masko Agent's library

    func testCopiedMascotsJoinTheLibraryOnce() {
        let store = MascotStore()
        let before = store.mascots.count
        let foxy = mascot("Foxy", clip: "foxy")

        let added = store.addFromMaskoForMac([foxy])
        let addedAgain = store.addFromMaskoForMac([foxy, mascot("Foxy", clip: "foxy")])

        XCTAssertEqual(added.map(\.id), [foxy.id])
        XCTAssertTrue(addedAgain.isEmpty, "the same mascot, by id or by what it plays, is not added twice")
        XCTAssertEqual(store.mascots.count, before + 1)
        store.remove(id: foxy.id)
    }
}
