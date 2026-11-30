import AppKit
import Foundation
import XCTest
@testable import masko

/// Rules of the keyboard: which key reaches which card, stored shortcuts,
/// the Accessibility gate and the surfaces that close by themselves.
@MainActor
final class KeyboardPropertyTests: PropertySuite {
    private var sandbox: TestSandbox!
    private var notifications: NotificationStore!

    override func setUp() async throws {
        sandbox = TestSandbox()
        notifications = NotificationStore(storageDirectory: sandbox.directory)
    }

    override func tearDown() async throws {
        notifications.stopTimers()
        notifications = nil
        sandbox.cleanup()
    }

    private static let modifierBits: [UInt64] = [
        CGEventFlags.maskCommand.rawValue, CGEventFlags.maskShift.rawValue,
        CGEventFlags.maskControl.rawValue, CGEventFlags.maskAlternate.rawValue,
    ]

    private static func modifiers(_ g: inout Gen, nonEmpty: Bool = false) -> UInt64 {
        var bits = g.subset(modifierBits).reduce(0, |)
        if nonEmpty, bits == 0 { bits = g.pick(modifierBits) }
        return bits
    }

    // KEYS-02 (masko-desktop afbc5bd / d805dd8, v0.10.2): plain Escape denied permission cards while a CJK input method cleared its text.
    func testCardDecisionsNeedTheConfiguredModifierAndPlainEscapeOnlyClosesLightSurfaces() {
        forAll(runs: 400, generate: { g in
            (keyCode: Int64(g.bool(0.5) ? g.pick([53, 36, 76, 18, 19, 25, 35, 37, 46]) : g.int(0..<128)),
             modifiers: g.bool(0.3) ? 0 : Self.modifiers(&g), card: Self.modifiers(&g, nonEmpty: true))
        }) { input in
            let configuration = MaskoSurfaceShortcutConfiguration(
                cardShortcutsEnabled: true, shiftModifier: CGEventFlags.maskShift.rawValue,
                digitModifiers: input.card, focusKeyCode: 46, focusModifiers: input.card,
                confirmKeyCode: 36, confirmModifiers: input.card, dismissKeyCode: 53, dismissModifiers: input.card,
                expandKeyCode: 35, expandModifiers: input.card, collapseKeyCode: 37, collapseModifiers: input.card
            )
            let request = MaskoSurfaceShortcutMapper.command(
                keyCode: input.keyCode, modifiers: input.modifiers,
                policy: ControlInteractionSurface.interactionSurfaceDefinition.shortcuts, configuration: configuration
            )
            switch request {
            case .confirm?, .exit?, .select?:
                try expectEqual(input.modifiers, input.card, "a decision on a permission card without the card modifier")
            default:
                break
            }
            if input.modifiers == 0 { try expect(request == nil, "a plain key acted on a permission card: \(String(describing: request))") }
            for policy in [
                ControlInteractionSurface.toastSurfaceDefinition.shortcuts,
                SessionSwitcherStore.surfaceDefinition.shortcuts,
                AppMenuStore.surfaceDefinition.shortcuts,
            ] {
                let escape = MaskoSurfaceShortcutMapper.command(keyCode: 53, modifiers: 0, policy: policy, configuration: configuration)
                try expectEqual(escape, .exit, "plain Escape on a toast, the switcher or the menu")
            }
        }
    }

    // KEYS-03 (masko-desktop 8881b43 / 3f69640, v0.10.1, cfdef13, v0.26.6): the Accessibility dialog came back in a loop after a denial.
    func testForegroundReconcileStartsHotkeysOnlyThroughAnOpenGateAndThrottlesReconcile() async {
        await forAllAsync(runs: 40, generate: { g in
            g.array(1...8) { g in (seconds: g.pick([0.0, 5, 29, 30, 31, 90]), canStart: g.bool(), active: g.bool()) }
        }) { steps in
            let center = NotificationCenter()
            var now = Date(timeIntervalSince1970: 1_000)
            let coordinator = AppStoreLifecycleCoordinator(
                workspaceNotificationCenter: center, appNotificationCenter: NotificationCenter(), now: { now }
            )
            var canStart = false
            var active = false
            var starts = 0
            var reconciles = 0
            coordinator.installForegroundReconcileObserver(
                reconcileSessions: { reconciles += 1 },
                isHotkeyActive: { active },
                canStartHotkey: { canStart },
                startHotkey: { starts += 1 }
            )
            defer { coordinator.stop() }
            var expectedStarts = 0
            var expectedReconciles = 0
            var lastReconcile = Date.distantPast
            for step in steps {
                now = now.addingTimeInterval(step.seconds)
                canStart = step.canStart
                active = step.active
                center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
                for _ in 0..<5 { await Task.yield() }
                if step.canStart && !step.active { expectedStarts += 1 }
                if now.timeIntervalSince(lastReconcile) >= 30 {
                    lastReconcile = now
                    expectedReconciles += 1
                }
                try expectEqual(starts, expectedStarts, "hotkey starts after \(steps)")
                try expectEqual(reconciles, expectedReconciles, "session reconciles after \(steps)")
            }
        }
    }

    // KEYS-05 (masko-desktop 3428055, v0.31.0): a shortcut recorded on the A key (key code 0) was lost at relaunch.
    func testStoredShortcutsRoundTripEveryKeyCodeAndDefaultOnlyWhenNeverStored() {
        let keys = ["confirm_keyCode", "confirm_modifiers", "dismiss_keyCode", "dismiss_modifiers"]
        defer { keys.forEach { UserDefaults.app.removeObject(forKey: $0) } }
        forAll(runs: 300, generate: { g in
            (keyCode: g.bool(0.2) ? 0 : g.int(0...127), modifiers: Self.modifiers(&g, nonEmpty: true), storeDismiss: g.bool())
        }) { input in
            keys.forEach { UserDefaults.app.removeObject(forKey: $0) }
            UserDefaults.app.set(input.keyCode, forKey: "confirm_keyCode")
            UserDefaults.app.set(Int(input.modifiers), forKey: "confirm_modifiers")
            if input.storeDismiss { UserDefaults.app.set(input.keyCode, forKey: "dismiss_keyCode") }
            let manager = GlobalHotkeyManager()
            try expectEqual(manager.confirmKeyCode, Int64(input.keyCode), "stored confirm key code")
            try expectEqual(manager.confirmModifiers.rawValue, input.modifiers, "stored confirm modifiers")
            try expectEqual(manager.dismissKeyCode, input.storeDismiss ? Int64(input.keyCode) : 53, "dismiss key code")
            try expectEqual(manager.dismissModifiers, GlobalHotkeyManager.defaultCardModifiers, "never stored modifiers")
        }
    }

    // KEYS-07 (masko-desktop 61521a4, v0.15.2, 48255ef, v0.4.1): allow and deny shortcuts acted on the newest or a collapsed card.
    func testShortcutsActOnTheOldestOpenCardAndItCarriesTheBadges() async {
        let surface = ControlSurfaceTestFactory.interactionSurface(for: notifications)
        await forAllAsync(runs: 40, generate: { g in
            (count: g.int(1...5), collapsed: g.array(0...5) { g in g.int(0...4) })
        }) { input in
            var ids: [UUID] = []
            for _ in 0..<input.count {
                // Rows are ordered by their stored time, kept to the millisecond.
                try? await Task.sleep(nanoseconds: 2_000_000)
                let id = self.notifications.controlInteractionChannel.add(
                    event: EventFactory.makePermission(), transport: MockResponseTransport()
                )
                ids.append(try XCTUnwrap(id))
            }
            let collapsed = Set(input.collapsed.filter { $0 < ids.count }.map { ids[$0] })
            for id in collapsed { surface.collapse(interactionId: id) }
            let target = ids.first { !collapsed.contains($0) }
            let badged = surface.activeRequestCards.filter(\.isShortcutTarget).map(\.id)
            try expectEqual(badged.count, 1, "cards with the shortcut badges")
            if let target { try expectEqual(badged.first, target, "badges on the oldest open card") }
            surface.dismissTopRequestFromOverlayOrDeny()
            let open = surface.activeRequestIds
            try expectEqual(open, Set(ids).subtracting(target.map { [$0] } ?? []), "cards left after the deny shortcut")
            surface.resolveAll(decision: .deny)
        }
    }

    // KEYS-08 (masko-desktop 61521a4, v0.15.2, db4f454, v0.10.6): the expanded permission closed when another permission arrived.
    func testExpandedPanelStaysOnItsRequestUntilThatRequestIsResolved() {
        let surface = ControlSurfaceTestFactory.interactionSurface(for: notifications)
        let rehosting = MaskoSurfaceRehostingStore()
        let coordinator = makePresentationCoordinator(interactionSurface: surface, rehosting: rehosting)
        defer { coordinator.dismissExpandedRequest() }
        enum Step { case arrive, resolveOther(Int), resolveExpanded }
        forAll(runs: 120, generate: { g in
            g.array(1...10) { g -> Step in
                switch g.int(0..<6) {
                case 0, 1, 2: return .arrive
                case 3, 4: return .resolveOther(g.int(0...6))
                default: return .resolveExpanded
                }
            }
        }) { steps in
            surface.resolveAll(decision: .deny)
            coordinator.dismissExpandedRequest()
            _ = self.notifications.controlInteractionChannel.add(event: EventFactory.makePermission(), transport: MockResponseTransport())
            coordinator.showExpandedPermission()
            let expanded = try XCTUnwrap(surface.topVisibleRequestCard?.id)
            var expandedOpen = true
            for step in steps {
                switch step {
                case .arrive:
                    _ = self.notifications.controlInteractionChannel.add(event: EventFactory.makePermission(), transport: MockResponseTransport())
                case let .resolveOther(index):
                    let others = surface.activeRequestIds.subtracting([expanded]).sorted { $0.uuidString < $1.uuidString }
                    if !others.isEmpty { surface.decide(interactionId: others[index % others.count], .deny) }
                case .resolveExpanded:
                    if expandedOpen {
                        surface.decide(interactionId: expanded, .allow)
                        expandedOpen = false
                    }
                }
                coordinator.dismissIfExpandedRequestResolved(activeRequestIds: surface.activeRequestIds)
                try expectEqual(coordinator.isExpandedInteractionActive, expandedOpen, "expanded panel after \(step)")
                try expectEqual(
                    rehosting.contains(ControlInteractionSurface.interactionSurfaceDefinition.id), expandedOpen,
                    "the bubble is hidden exactly while the panel is open"
                )
            }
        }
    }

    private func makePresentationCoordinator(
        interactionSurface: ControlInteractionSurface,
        rehosting: MaskoSurfaceRehostingStore
    ) -> OverlayPresentationCoordinator {
        let sessions = FakeSessionReader()
        let channel = TerminalFocusChannel(
            sessionReader: sessions, terminalFocusHandler: { _, _, _ in },
            sessionFocusHandler: { _ in }, codexBridgeFocusHandler: { _ in false }
        )
        let router = InteractionActionRouter(
            resolver: notifications.controlResponseResolver, interactionReader: notifications,
            sessionReader: sessions, terminalFocusChannel: channel
        )
        let focus = ControlFocusSurface(
            interactionSurface: interactionSurface, sessionReader: sessions, interactionActionRouter: router,
            terminalFocusChannel: channel, sessionListOpenHandler: {}
        )
        return OverlayPresentationCoordinator(
            controlContext: OverlayControlContext(
                controlSessionSurface: ControlSessionSurface(sessionReader: sessions),
                controlInteractionSurface: interactionSurface,
                agentStatsChannel: ControlSurfaceTestFactory.agentStatsChannel(),
                controlFocusSurface: focus,
                hotkeyManager: GlobalHotkeyManager(),
                sessionSwitcherStore: SessionSwitcherStore(),
                surfaceRehostingStore: rehosting,
                mascotInputBus: NoopMascotInputBus(),
                interactionObserver: nil
            ),
            host: presentationHost,
            expandedPresenter: OverlayExpandedRequestPresenter(),
            delayedScheduler: { _, _ in }
        )
    }

    private let presentationHost = PropertyPresentationHost()

    private static let routedDefinitions: [MaskoSurfaceDefinition] = [
        ControlInteractionSurface.toastSurfaceDefinition,
        ControlInteractionSurface.interactionSurfaceDefinition,
        SessionSwitcherStore.surfaceDefinition,
        AppMenuStore.surfaceDefinition,
    ]

    private static func participant(_ g: inout Gen, _ definition: MaskoSurfaceDefinition, index: Int) -> MaskoSurfaceParticipant {
        MaskoSurfaceParticipant(
            id: definition.id,
            frame: NSRect(x: Double(g.int(0...2)) * 150, y: 0, width: 200, height: 200),
            priority: Double(g.int(0...100)),
            archetype: definition.archetype,
            mode: g.pick(MaskoAppSurfaceAttentionMode.allCases),
            cardinality: definition.cardinality,
            sequence: index,
            updatedAt: Date(timeIntervalSince1970: Double(g.int(0...3)))
        )
    }

    private func routedSurface(_ decisions: [MaskoSurfaceParticipantDecision], calls: inout [String: Int]) -> String? {
        var seen: [String: Int] = [:]
        let registry = MaskoSurfaceCommandRegistry()
        for definition in Self.routedDefinitions {
            registry.register(definition) { _ in
                seen[definition.id, default: 0] += 1
                return true
            }
        }
        let router = MaskoSurfaceCommandRouter(hotkeyManager: GlobalHotkeyManager(), registry: registry)
        router.applySurfaceDecisions(decisions)
        let handled = router.route(.exit)
        calls = seen
        let route = registry.route(for: decisions)?.surfaceID
        XCTAssertEqual(handled, route != nil)
        return route
    }

    // KEYS-09 (masko-desktop 46fba13, v0.9.1): three booleans decided which card the keys acted on.
    func testKeysRouteOnlyToTheHighestRankedVisibleSurfaceWhateverTheOrder() {
        forAll(runs: 300, generate: { g -> [MaskoSurfaceParticipant] in
            Self.routedDefinitions.enumerated()
                .filter { _ in g.bool(0.6) }
                .map { Self.participant(&g, $0.element, index: $0.offset) }
        }) { participants in
            let decisions = MaskoSurfaceArbiter.resolve(participants)
            var calls: [String: Int] = [:]
            let route = self.routedSurface(decisions, calls: &calls)
            let scope = Dictionary(uniqueKeysWithValues: Self.routedDefinitions.map { ($0.id, $0.shortcutScope.precedenceRank) })
            let visible = decisions.filter(\.isVisible).map(\.participant)
            let expected = visible.max { lhs, rhs in
                if scope[lhs.id]! != scope[rhs.id]! { return scope[lhs.id]! < scope[rhs.id]! }
                return MaskoSurfaceArbiter.ranksAhead(rhs, lhs)
            }
            try expectEqual(route, expected?.id, "routed surface for \(decisions.map { ($0.participant.id, $0.isVisible) })")
            try expectEqual(calls, expected.map { [$0.id: 1] } ?? [:], "handlers that received the key")
            var shuffled = decisions
            shuffled.reverse()
            var ignored: [String: Int] = [:]
            try expectEqual(self.routedSurface(shuffled, calls: &ignored), route, "route depends on decision order")
        }
    }

    // KEYS-12 (masko-desktop 8af7ddf snapshot): a menu hidden behind a card still swallowed Escape.
    func testASuppressedSurfaceNeverConsumesAKeyAndIsRoutedAgainOnceShown() {
        forAll(runs: 300, generate: { g -> [(MaskoSurfaceParticipant, Bool)] in
            Self.routedDefinitions.enumerated()
                .filter { _ in g.bool(0.7) }
                .map { (Self.participant(&g, $0.element, index: $0.offset), g.bool()) }
        }) { entries in
            let decisions = entries.map { MaskoSurfaceParticipantDecision(participant: $0.0, isVisible: $0.1, visibilityReason: nil, blockerId: nil) }
            var calls: [String: Int] = [:]
            let route = self.routedSurface(decisions, calls: &calls)
            for decision in decisions where !decision.isVisible {
                try expect(route != decision.participant.id, "suppressed \(decision.participant.id) took the route")
                try expect(calls[decision.participant.id] == nil, "suppressed \(decision.participant.id) consumed a key")
            }
            try expectEqual(route == nil, !decisions.contains(where: \.isVisible), "a visible surface got no key")
            // The suppression ends: the surface is shown and can be routed again.
            for decision in decisions where !decision.isVisible {
                let alone = [MaskoSurfaceParticipantDecision(participant: decision.participant, isVisible: true, visibilityReason: nil, blockerId: nil)]
                var shownCalls: [String: Int] = [:]
                try expectEqual(self.routedSurface(alone, calls: &shownCalls), decision.participant.id, "a surface shown again is routed")
            }
        }
    }

    // KEYS-10 (masko-desktop 185049b, v0.12.1): the session switcher stayed open and kept the keyboard.
    func testSwitcherAndMenuCloseExactlyTheIdleDelayAfterTheLastInteraction() {
        forAll(runs: 400, generate: { g in
            // Interaction times after the open at 0, in seconds.
            g.array(0...8) { g in Double(g.int(1...140)) / 10 }.sorted()
        }) { interactions in
            // The quick actions menu's check loop: sleep, then close or wait the rest.
            let origin = Date(timeIntervalSince1970: 10_000)
            var wake = IdleAutoDismiss.delay
            var closedAt: Double?
            for _ in 0..<100 {
                let last = ([0] + interactions.filter { $0 <= wake }).max()!
                if let left = IdleAutoDismiss.remaining(since: origin.addingTimeInterval(last), now: origin.addingTimeInterval(wake)) {
                    try expect(left > 0 && left <= IdleAutoDismiss.delay, "wait of \(left) s")
                    wake += left
                } else {
                    closedAt = wake
                    break
                }
            }
            let closeTime = try XCTUnwrap(closedAt)
            let lastBeforeClose = ([0] + interactions.filter { $0 <= closeTime }).max()!
            try expect(abs(closeTime - (lastBeforeClose + IdleAutoDismiss.delay)) < 1e-6,
                       "closed at \(closeTime) s, last interaction at \(lastBeforeClose) s")
            try expect(!interactions.contains { $0 > lastBeforeClose && $0 < closeTime }, "an interaction did not restart the delay")
            try expectEqual(IdleAutoDismiss.remaining(since: nil, now: origin), nil, "no interaction to wait for")
        }
    }
}

@MainActor
private final class PropertyPresentationHost: OverlayPresentationCoordinatorHost {
    var presentationHostVisibleFrame = NSRect(x: 0, y: 0, width: 800, height: 600)
    func orderPresentationPermissionPanelFront() {}
    func repositionPresentationHUD() {}
    func surfaceParticipationChanged() {}
    func delegatePresentationWindow(_ panel: NSPanel) {}
}
