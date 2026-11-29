import XCTest
@testable import masko

@MainActor
final class AppStoreInstallRouteCoordinatorTests: XCTestCase {

    func testStopClearsInstallRouteHandler() {
        let localServer = LocalServer()
        let coordinator = AppStoreInstallRouteCoordinator(
            localServer: localServer,
            useMascot: { _ in }
        )

        coordinator.install()
        XCTAssertNotNil(localServer.onDevMascotInstallReceived)
        XCTAssertNotNil(localServer.onDevMascotRemoveReceived)

        coordinator.stop()
        XCTAssertNil(localServer.onDevMascotInstallReceived)
        XCTAssertNil(localServer.onDevMascotRemoveReceived)
    }

    func testDevInstallInstallsAndPutsTheMascotOnTheDeskByDefault() async throws {
        let localServer = LocalServer()
        let mascotId = UUID()
        var installedSlugs: [String?] = []
        var usedIds: [UUID] = []
        let coordinator = AppStoreInstallRouteCoordinator(
            localServer: localServer,
            installDevMascot: { request in
                installedSlugs.append(request.slug)
                return mascotId
            },
            useMascot: { id in
                usedIds.append(id)
            }
        )

        coordinator.install()

        localServer.onDevMascotInstallReceived?(
            DevMascotInstallRequest(
                slug: "watermelon-axolotl-dev",
                activate: nil,
                config: makeConfig(name: "Watermelon Axolotl")
            )
        )
        await drainMainActor()

        XCTAssertEqual(installedSlugs, ["watermelon-axolotl-dev"])
        XCTAssertEqual(usedIds, [mascotId])
    }

    func testDevRemoveRemovesWithoutUsingAMascot() async throws {
        let localServer = LocalServer()
        var removeRequests: [DevMascotRemoveRequest] = []
        var usedIds: [UUID] = []
        let coordinator = AppStoreInstallRouteCoordinator(
            localServer: localServer,
            removeDevMascots: { request in
                removeRequests.append(request)
                return 2
            },
            useMascot: { usedIds.append($0) }
        )

        coordinator.install()

        localServer.onDevMascotRemoveReceived?(
            DevMascotRemoveRequest(slug: "watermelon-axolotl-dev", name: nil)
        )
        await drainMainActor()

        XCTAssertEqual(removeRequests.map(\.slug), ["watermelon-axolotl-dev"])
        XCTAssertTrue(usedIds.isEmpty)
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

    private func drainMainActor() async {
        await Task.yield()
        try? await Task.sleep(nanoseconds: 20_000_000)
        await Task.yield()
    }
}
