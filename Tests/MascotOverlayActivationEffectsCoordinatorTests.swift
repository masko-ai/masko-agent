import XCTest
@testable import masko

@MainActor
final class MascotOverlayActivationEffectsCoordinatorTests: XCTestCase {
    func testPersistentCommitsTrackActivatedThenChangedAndUsePersistentIdentity() {
        var tracked: [(AnalyticsEvent, String?)] = []
        let firstId = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let secondId = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        var identities = [
            MascotAnalyticsIdentity(name: "Shared Name", id: firstId),
            MascotAnalyticsIdentity(name: "Shared Name", id: secondId),
        ]
        var visibleMascotIds: [UUID?] = []
        let coordinator = MascotOverlayActivationEffectsCoordinator(
            track: { event, properties in
                tracked.append((event, properties["mascot_name"] as? String))
            },
            setVisibleMascot: { visibleMascotIds.append($0?.id) },
            persistentMascotIdentity: { _ in identities.removeFirst() },
            preload: { _ in },
            persistConfig: { _ in }
        )

        coordinator.runtimeDidCommit(config: makeConfig(name: "Shared Name"))
        coordinator.runtimeDidCommit(config: makeConfig(name: "Shared Name"))

        XCTAssertEqual(visibleMascotIds, [firstId, secondId])
        XCTAssertEqual(tracked.count, 2)
        XCTAssertEqual(tracked[0].0, .mascotActivated)
        XCTAssertEqual(tracked[0].1, "Shared Name")
        XCTAssertEqual(tracked[1].0, .mascotChanged)
        XCTAssertEqual(tracked[1].1, "Shared Name")
    }

    func testTeardownClearsVisibleMascot() {
        var visibleMascotNames: [String?] = []
        let coordinator = MascotOverlayActivationEffectsCoordinator(
            track: { _, _ in },
            setVisibleMascot: { visibleMascotNames.append($0?.name) },
            preload: { _ in },
            persistConfig: { _ in }
        )

        coordinator.runtimeDidCommit(config: makeConfig(name: "Visible"))
        coordinator.runtimeDidTeardown()

        XCTAssertEqual(visibleMascotNames, ["Visible", nil])
    }

    func testPreloadAndPersistRouteThroughInjectedEffects() async {
        var preloaded: [String] = []
        var persisted: [Data] = []
        let preloadFinished = expectation(description: "preload finished")
        let coordinator = MascotOverlayActivationEffectsCoordinator(
            track: { _, _ in },
            setVisibleMascot: { _ in },
            preload: {
                preloaded.append($0.name)
                preloadFinished.fulfill()
            },
            persistConfig: { persisted.append($0) }
        )
        let data = Data([1, 2, 3])

        coordinator.preloadVideos(for: makeConfig(name: "Otto"))
        coordinator.persistConfig(data)
        await fulfillment(of: [preloadFinished], timeout: 1)

        XCTAssertEqual(preloaded, ["Otto"])
        XCTAssertEqual(persisted, [data])
    }

    func testStartingANewPreloadCancelsTheSupersededMascotPreload() async {
        let firstStarted = expectation(description: "first preload started")
        let firstCancelled = expectation(description: "first preload cancelled")
        let secondFinished = expectation(description: "second preload finished")
        let coordinator = MascotOverlayActivationEffectsCoordinator(
            track: { _, _ in },
            setVisibleMascot: { _ in },
            preload: { config in
                if config.name == "First" {
                    firstStarted.fulfill()
                    do {
                        try await Task.sleep(nanoseconds: 10_000_000_000)
                    } catch {
                        firstCancelled.fulfill()
                    }
                } else {
                    secondFinished.fulfill()
                }
            },
            persistConfig: { _ in }
        )

        coordinator.preloadVideos(for: makeConfig(name: "First"))
        await fulfillment(of: [firstStarted], timeout: 1)
        coordinator.preloadVideos(for: makeConfig(name: "Second"))
        await fulfillment(of: [firstCancelled, secondFinished], timeout: 1)
    }

    private func makeConfig(name: String) -> MaskoAnimationConfig {
        MaskoAnimationConfig(
            version: "1.0",
            name: name,
            initialNode: "idle",
            autoPlay: true,
            nodes: [
                MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil),
            ],
            edges: [
                MaskoAnimationEdge(
                    id: "idle-loop",
                    source: "idle",
                    target: "idle",
                    isLoop: true,
                    duration: 1.0,
                    conditions: nil,
                    conditionGroups: nil,
                    videos: MaskoAnimationVideos(webm: nil, hevc: nil),
                    priority: nil,
                    speed: nil,
                    sound: nil,
                    movement: nil
                ),
            ],
            inputs: nil,
            physics: nil
        )
    }
}
