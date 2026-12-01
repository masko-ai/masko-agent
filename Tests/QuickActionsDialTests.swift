import XCTest
@testable import masko

/// The quick actions dial as AppStore drives it: its first level, the
/// levels Snooze, Size and Change mascot open in the same ring, and the
/// mascot picker's order. No overlay is connected, so nothing reaches the
/// desk.
@MainActor
final class QuickActionsDialTests: XCTestCase {
    private var appStore: AppStore!

    override func setUp() {
        super.setUp()
        try? FileManager.default.removeItem(
            at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json")
        )
        appStore = AppStore()
    }

    override func tearDown() {
        appStore.mascotStore.removeDevMascots(slug: nil, name: "Dial Older")
        appStore.mascotStore.removeDevMascots(slug: nil, name: "Dial Newer")
        appStore.mascotStore.removeDevMascots(slug: nil, name: "Dial Active")
        appStore = nil
        try? FileManager.default.removeItem(
            at: LocalStorage.appSupportDir.appendingPathComponent("mascots.json")
        )
        super.tearDown()
    }

    func testTheFirstLevelHoldsTheFiveActions() {
        XCTAssertEqual(
            appStore.buildAppMenuItems(),
            [.sessions, .connectMenu, .changeMascot, .snoozeMenu, .settingsMenu]
        )
    }

    func testRightClickOpensTheDialAndSnoozeOpensItsLevel() {
        appStore.appMenuStore.onOpenRequest?(.rightClick)
        XCTAssertTrue(appStore.appMenuStore.isActive)

        appStore.appMenuStore.tapConfirm(index: 3)

        XCTAssertTrue(appStore.appMenuStore.isActive)
        XCTAssertEqual(appStore.appMenuStore.items, AppMenuItem.snoozeLevel())
        XCTAssertEqual(appStore.appMenuStore.selectedItem, .snooze(minutes: 15))

        // Back returns to the first level, on Snooze.
        appStore.appMenuStore.tapConfirm(index: 0)
        XCTAssertEqual(appStore.appMenuStore.items, appStore.buildAppMenuItems())
        XCTAssertEqual(appStore.appMenuStore.selectedItem, .snoozeMenu)

        // A length closes the dial.
        appStore.appMenuStore.tapConfirm(index: 3)
        appStore.appMenuStore.tapConfirm(index: 3)
        XCTAssertFalse(appStore.appMenuStore.isActive)
    }

    func testSettingsOpensSizeMuteHideYourOwnMascotAndQuit() {
        appStore.appMenuStore.onOpenRequest?(.doubleTap)

        appStore.appMenuStore.tapConfirm(index: 4)

        let level = appStore.appMenuStore.items
        XCTAssertEqual(level.first, .back)
        XCTAssertEqual(level[1], .sizeMenu)
        XCTAssertTrue(level.contains(.hideMascot))
        XCTAssertTrue(level.contains(.ownMascot))
        XCTAssertEqual(level.last, .quit)
        XCTAssertLessThanOrEqual(level.count, 7)
    }

    func testSizeOpensItsLevelOnTheCurrentSize() {
        appStore.appMenuStore.onOpenRequest?(.doubleTap)

        appStore.appMenuStore.tapConfirm(index: 4)
        appStore.appMenuStore.tapConfirm(index: 1)

        XCTAssertEqual(
            appStore.appMenuStore.items,
            AppMenuItem.sizeLevel(currentPixels: OverlaySize.medium.rawValue)
        )
        XCTAssertEqual(appStore.appMenuStore.selectedItem, .size(.medium, isCurrent: true))
    }

    func testAPresetSizeEndsTheSizeLevelAndClosesTheDial() {
        appStore.appMenuStore.onOpenRequest?(.doubleTap)
        appStore.appMenuStore.tapConfirm(index: 4)
        appStore.appMenuStore.tapConfirm(index: 1)

        let level = appStore.appMenuStore.items
        XCTAssertEqual(level.last, .size(.huge, isCurrent: false))

        appStore.appMenuStore.tapConfirm(index: level.count - 1)

        XCTAssertFalse(appStore.appMenuStore.isActive)
    }

    func testChangeMascotListsTheMascotOnTheDeskFirstThenTheNewest() throws {
        let older = appStore.mascotStore.addOrUpdateFromDev(
            config: MascotFixtures.config(name: "Dial Older"), slug: "dial-older"
        )
        let active = appStore.mascotStore.addOrUpdateFromDev(
            config: MascotFixtures.config(name: "Dial Active"), slug: "dial-active"
        )
        let newer = appStore.mascotStore.addOrUpdateFromDev(
            config: MascotFixtures.config(name: "Dial Newer"), slug: "dial-newer"
        )
        appStore.setActiveMascotId(active.id)

        let ids = appStore.mascotPickerItems().compactMap { item -> UUID? in
            guard case let .mascot(id, _, _, _) = item else { return nil }
            return id
        }
        XCTAssertEqual(ids, [active.id, newer.id, older.id])
        XCTAssertEqual(appStore.mascotPickerItems().first?.isCurrent, true)

        appStore.appMenuStore.onOpenRequest?(.doubleTap)
        appStore.appMenuStore.tapConfirm(index: 2)

        let level = appStore.appMenuStore.items
        XCTAssertEqual(level.first, .back)
        XCTAssertEqual(level.count, 4)
        XCTAssertTrue(appStore.appMenuStore.isActive)
        XCTAssertEqual(appStore.appMenuStore.selectedIndex, 1)
    }

    func testChangeMascotWithNoMascotStaysOnTheFirstLevel() {
        appStore.appMenuStore.onOpenRequest?(.doubleTap)

        appStore.appMenuStore.tapConfirm(index: 2)

        XCTAssertEqual(appStore.appMenuStore.items, appStore.buildAppMenuItems())
    }

    func testTheDefaultMascotIsNotFetchedWhenTheLibraryHasOne() async {
        _ = appStore.mascotStore.addOrUpdateFromDev(
            config: MascotFixtures.config(name: "Dial Active"), slug: "dial-active"
        )
        let overlayManager = OverlayManager()
        // An unreachable base URL: a fetch would fail, and nothing changes.
        await appStore.installDefaultMascotIfNeeded(
            overlayManager: overlayManager,
            service: DefaultMascotService(baseURL: "https://example.invalid")
        )
        XCTAssertEqual(appStore.mascotStore.mascots.map(\.name), ["Dial Active"])
        XCTAssertFalse(appStore.isInstallingDefaultMascot)
    }

    func testAMacWithNoMascotStaysEmptyWhenKoCannotBeFetched() async {
        let overlayManager = OverlayManager()
        // The failure an unreachable host gives, without waiting for the
        // network (it took 0.7 s).
        var service = DefaultMascotService(baseURL: "https://example.invalid")
        service.fetchPublicRelease = { _, _ in .transport(URLError(.cannotFindHost)) }
        await appStore.installDefaultMascotIfNeeded(
            overlayManager: overlayManager,
            service: service
        )
        XCTAssertTrue(appStore.mascotStore.mascots.isEmpty)
        XCTAssertNil(appStore.activeMascotId)
    }

    func testAMascotChipShowsItsFirstPose() {
        var config = MascotFixtures.config(name: "Dial Active")
        config = MaskoAnimationConfig(
            version: config.version,
            name: config.name,
            initialNode: "idle",
            autoPlay: config.autoPlay,
            nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: "https://example.com/idle.png")],
            edges: config.edges
        )
        XCTAssertEqual(MascotThumbnail.url(for: config)?.absoluteString, "https://example.com/idle.png")
        XCTAssertNil(MascotThumbnail.url(for: MascotFixtures.config(name: "No picture")))
    }
}
