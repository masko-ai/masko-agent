import XCTest
@testable import masko

@MainActor
final class WhatsNewTalkTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "whats-new-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func edge(_ id: String, from source: String, to target: String, on input: String? = nil, clip: String? = nil) -> MaskoAnimationEdge {
        MaskoAnimationEdge(
            id: id, source: source, target: target, isLoop: source == target, duration: 1,
            conditions: input.map { [MaskoAnimationCondition(input: $0, op: "==", value: .bool(true))] },
            videos: MaskoAnimationVideos(webm: nil, hevc: clip.map { "https://clips.example/\($0).mov" })
        )
    }

    private func canvas(talkClip: String?) -> MaskoAnimationConfig {
        var edges = [edge("idle-loop", from: "idle", to: "idle", clip: "idle")]
        var inputs: [MaskoAnimationInput] = []
        if let talkClip {
            edges += [
                edge("talk-start", from: "idle", to: "whatsNew:a", on: WhatsNewTalk.input, clip: talkClip),
                edge("talk-end", from: "whatsNew:a", to: "idle", clip: "\(talkClip)-end"),
            ]
            inputs = [MaskoAnimationInput(name: WhatsNewTalk.input, type: "boolean", defaultValue: .bool(false), system: false)]
        }
        return MaskoAnimationConfig(
            version: "1", name: "Test", initialNode: "idle", autoPlay: true,
            nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil)],
            edges: edges, inputs: inputs
        )
    }

    func testACanvasHasATalkWhenItDeclaresTheInput() {
        XCTAssertTrue(WhatsNewTalk.canPlay(canvas(talkClip: "mcp")))
        XCTAssertFalse(WhatsNewTalk.canPlay(canvas(talkClip: nil)))
    }

    func testTheTalkIsItsStartAndTheClipsThroughItsPoses() {
        let config = canvas(talkClip: "mcp")
        XCTAssertEqual(config.edges.filter(WhatsNewTalk.isTalkClip).map(\.id), ["talk-start", "talk-end"])
    }

    func testATalkIsUnheardUntilItPlayedAndANewTalkIsUnheardAgain() {
        let first = canvas(talkClip: "mcp")
        XCTAssertTrue(WhatsNewTalk.isUnheard(in: first, defaults: defaults))

        WhatsNewTalk.markHeard(in: first, defaults: defaults)

        XCTAssertFalse(WhatsNewTalk.isUnheard(in: first, defaults: defaults))
        XCTAssertTrue(WhatsNewTalk.isUnheard(in: canvas(talkClip: "next-update"), defaults: defaults),
                      "the canvas swapped its talk for a new one")
        XCTAssertFalse(WhatsNewTalk.isUnheard(in: canvas(talkClip: nil), defaults: defaults), "no talk, nothing to hear")
    }

    func testSettingsShowsWhatsNewInPlaceOfTheTourAndStaysAtSevenChips() {
        let withTalk = AppMenuItem.settingsLevel(isMuted: false, canReplayTour: true, hasWhatsNew: true)
        XCTAssertTrue(withTalk.contains(.whatsNew))
        XCTAssertFalse(withTalk.contains(.replayTour), "with a talk, the tour is replayed from the menu bar")
        XCTAssertEqual(withTalk.count, 7)
        XCTAssertTrue(AppMenuItem.settingsLevel(isMuted: false, canReplayTour: true).contains(.replayTour))
    }
}
