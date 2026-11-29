import Foundation
import Testing
@testable import masko

@MainActor
struct AppMenuStoreTests {
    @Test
    func outsideClickDismissesMenuAndNotifiesPresentationOwner() {
        let store = AppMenuStore()
        var dismissalCount = 0
        store.onAutoDismiss = { dismissalCount += 1 }
        store.open(items: [.sessions])

        store.dismissFromOutsideClick()

        #expect(!store.isActive)
        #expect(store.items.isEmpty)
        #expect(dismissalCount == 1)
    }

    @Test
    func outsideClickWhileClosedDoesNothing() {
        let store = AppMenuStore()
        var dismissalCount = 0
        store.onAutoDismiss = { dismissalCount += 1 }

        store.dismissFromOutsideClick()

        #expect(dismissalCount == 0)
    }

    // MARK: Levels

    @Test
    func aLevelOpensInTheSameRingAndBackReturnsToTheSelection() {
        let (store, recorder) = makeStore()
        store.open(items: [.sessions, .changeMascot, .snoozeMenu, .sizeMenu])
        store.selectIndex(2)

        let item = store.confirm()
        #expect(item == .snoozeMenu)
        // A level item keeps the dial open.
        #expect(store.isActive)
        store.push(items: AppMenuItem.snoozeLevel(), selectedIndex: 1)

        #expect(store.canGoBack)
        #expect(store.items.first == .back)
        #expect(store.selectedItem == .snooze(minutes: 15))
        #expect(store.pop())
        #expect(store.items == [.sessions, .changeMascot, .snoozeMenu, .sizeMenu])
        #expect(store.selectedIndex == 2)
        #expect(!store.canGoBack)
        #expect(!store.pop())
        // One open, no dismissal: the level change is not a new session.
        #expect(recorder.events.filter { $0.event == .radialMenuOpened }.count == 1)
        #expect(!recorder.events.contains { $0.event == .radialMenuDismissed })
    }

    @Test
    func aLeafClosesTheDialFromAnyLevel() {
        let (store, _) = makeStore()
        store.open(items: [.snoozeMenu])
        store.push(items: AppMenuItem.snoozeLevel(), selectedIndex: 2)

        let item = store.confirm()

        #expect(item == .snooze(minutes: 30))
        #expect(!store.isActive)
        #expect(!store.canGoBack)
    }

    @Test
    func replacingALevelKeepsWhatBackReturnsTo() {
        let (store, _) = makeStore()
        store.open(items: [.sessions, .changeMascot])
        store.push(items: [.back, .moreMascots(page: 1)])

        store.replaceLevel(items: [.back, .moreMascots(page: 0)], selectedIndex: 1)

        #expect(store.selectedItem == .moreMascots(page: 0))
        #expect(store.pop())
        #expect(store.items == [.sessions, .changeMascot])
    }

    @Test
    func escapeStepsBackBeforeClosing() {
        let (store, _) = makeStore()
        var closed = 0
        let handler = MaskoAppMenuSurfaceCommandHandler(
            store: store,
            activate: { _ in },
            close: { closed += 1; store.close() }
        )
        store.open(items: [.sizeMenu])
        store.push(items: AppMenuItem.sizeLevel(currentPixels: 150))

        _ = handler.handle(.exit)
        #expect(store.items == [.sizeMenu])
        #expect(closed == 0)

        _ = handler.handle(.exit)
        #expect(closed == 1)
        #expect(!store.isActive)
    }

    @Test
    func surfaceConfirmOfALevelItemDoesNotClose() {
        let (store, _) = makeStore()
        var activated: [AppMenuItem] = []
        var closed = 0
        let handler = MaskoAppMenuSurfaceCommandHandler(
            store: store,
            activate: { activated.append($0) },
            close: { closed += 1 }
        )
        store.open(items: [.changeMascot, .sessions])

        _ = handler.handle(.confirm)

        #expect(activated == [.changeMascot])
        #expect(closed == 0)
        #expect(store.isActive)
    }

    // MARK: Analytics

    @Test
    func openSendsItsTrigger() {
        let (store, recorder) = makeStore()

        store.open(items: [.sessions, .changeMascot], trigger: .rightClick)

        #expect(recorder.events.map(\.event) == [.radialMenuOpened])
        #expect(recorder.events[0].properties["trigger"] as? String == "right_click")
        #expect(recorder.events[0].properties["item_count"] as? Int == 2)
    }

    @Test
    func openDefaultsToDoubleTap() {
        let (store, recorder) = makeStore()

        store.open(items: [.sessions])

        #expect(recorder.events[0].properties["trigger"] as? String == "double_tap")
    }

    @Test
    func reopeningWhileOpenSendsNoDismissedOpenedPair() {
        let (store, recorder) = makeStore()
        store.open(items: [.sessions], trigger: .doubleTap)

        store.open(items: [.sessions, .changeMascot], trigger: .rightClick)

        #expect(recorder.events.map(\.event) == [.radialMenuOpened])
        #expect(store.isActive)
        #expect(store.items == [.sessions, .changeMascot])
    }

    @Test
    func wedgeClickSendsPointerInput() {
        let (store, recorder) = makeStore()
        var confirmed: [AppMenuItem] = []
        store.onConfirm = { confirmed.append($0) }
        store.open(items: [.sessions, .changeMascot])

        store.tapConfirm(index: 0)

        #expect(confirmed == [.sessions])
        let selected = recorder.events.last
        #expect(selected?.event == .radialMenuActionSelected)
        #expect(selected?.properties["input"] as? String == "pointer")
        #expect(selected?.properties["level"] as? Int == 0)
        #expect(!recorder.events.contains { $0.event == .radialMenuDismissed })
    }

    @Test
    func aMascotChoiceNeverSendsTheMascotName() {
        let (store, recorder) = makeStore()
        store.open(items: [.changeMascot])
        store.push(items: [.back, .mascot(id: UUID(), name: "Secret Fox", thumbnailURL: nil, isActive: false)], selectedIndex: 1)

        _ = store.confirm()

        let selected = recorder.events.last
        #expect(selected?.properties["action"] as? String == "use_mascot")
        #expect(selected?.properties["level"] as? Int == 1)
        #expect(!selected!.properties.values.contains { ($0 as? String)?.contains("Fox") == true })
    }

    @Test
    func closingStillSendsDismissed() {
        let (store, recorder) = makeStore()
        store.open(items: [.sessions])

        store.close()

        #expect(recorder.events.map(\.event) == [.radialMenuOpened, .radialMenuDismissed])
        #expect(recorder.events[1].properties["reason"] as? String == "closed")
    }

    private func makeStore() -> (AppMenuStore, AppMenuEventRecorder) {
        let store = AppMenuStore()
        let recorder = AppMenuEventRecorder()
        store.track = { event, properties in
            recorder.events.append((event, properties))
        }
        return (store, recorder)
    }
}

/// The dial's items and levels. Pure.
struct AppMenuItemTests {
    @Test
    func snoozeLevelOffersTheOldLengthsAfterBack() {
        #expect(AppMenuItem.snoozeLevel() == [
            .back, .snooze(minutes: 15), .snooze(minutes: 30), .snooze(minutes: 60),
            .snooze(minutes: 120), .snooze(minutes: 0),
        ])
        #expect(AppMenuItem.snooze(minutes: 0).title == "Until I wake it")
        #expect(AppMenuItem.snooze(minutes: 60).title == "1 hour")
        #expect(AppMenuItem.snooze(minutes: 120).title == "2 hours")
        #expect(AppMenuItem.snooze(minutes: 15).title == "15 minutes")
        #expect(AppMenuItem.snooze(minutes: 120).chipContent == .text("2h"))
        #expect(AppMenuItem.snooze(minutes: 0).chipContent == .symbol("infinity"))
    }

    @Test
    func sizeLevelMarksTheCurrentSize() {
        let level = AppMenuItem.sizeLevel(currentPixels: OverlaySize.large.rawValue)
        #expect(level.first == .back)
        #expect(level.count == OverlaySize.allCases.count + 1)
        #expect(level.filter(\.isCurrent) == [.size(.large, isCurrent: true)])
        // A size the drag handle picked marks no preset.
        #expect(AppMenuItem.sizeLevel(currentPixels: 173).filter(\.isCurrent).isEmpty)
    }

    @Test
    func sizeLevelEndsWithXXL() {
        let level = AppMenuItem.sizeLevel(currentPixels: OverlaySize.medium.rawValue)
        #expect(level == [
            .back,
            .size(.small, isCurrent: false),
            .size(.medium, isCurrent: true),
            .size(.large, isCurrent: false),
            .size(.extraLarge, isCurrent: false),
            .size(.huge, isCurrent: false),
        ])
    }

    @Test
    func mascotLevelPagesWithMoreThatWraps() {
        let mascots = (0..<7).map { AppMenuItem.mascot(id: UUID(), name: "M\($0)", thumbnailURL: nil, isActive: $0 == 0) }

        let first = AppMenuItem.mascotLevel(mascots, page: 0)
        #expect(first.first == .back)
        #expect(Array(first.dropFirst().prefix(5)) == Array(mascots.prefix(5)))
        #expect(first.last == .moreMascots(page: 1))

        let second = AppMenuItem.mascotLevel(mascots, page: 1)
        #expect(Array(second.dropFirst().dropLast()) == Array(mascots.suffix(2)))
        #expect(second.last == .moreMascots(page: 0))

        let few = AppMenuItem.mascotLevel(Array(mascots.prefix(3)), page: 0)
        #expect(few == [.back] + Array(mascots.prefix(3)))
    }

    @Test
    func onlyContainersOpenALevel() {
        let opens: [AppMenuItem] = [.changeMascot, .snoozeMenu, .sizeMenu, .moreMascots(page: 0), .back]
        let leaves: [AppMenuItem] = [
            .sessions, .snooze(minutes: 15), .size(.small, isCurrent: false),
            .mascot(id: UUID(), name: "Ko", thumbnailURL: nil, isActive: false),
        ]
        #expect(opens.allSatisfy { $0.opensLevel })
        #expect(leaves.allSatisfy { !$0.opensLevel })
    }

    @Test
    func aMascotChipShowsItsPictureOrItsFirstLetter() {
        let url = URL(string: "https://example.com/ko.png")
        let item = AppMenuItem.mascot(id: UUID(), name: "ko", thumbnailURL: url, isActive: true)
        #expect(item.chipContent == .thumbnail(url, fallback: "K"))
        #expect(item.isCurrent)
        #expect(item.title == "ko")
    }
}

@MainActor
private final class AppMenuEventRecorder {
    var events: [(event: AnalyticsEvent, properties: [String: Any])] = []
}
