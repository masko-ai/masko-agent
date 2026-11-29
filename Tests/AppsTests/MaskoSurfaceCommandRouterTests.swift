import XCTest
@testable import masko

@MainActor
final class MaskoSurfaceCommandRouterTests: XCTestCase {
    func testVisibleHostSurfaceReceivesExit() {
        let hotkeys = GlobalHotkeyManager()
        var hostCommands: [MaskoSurfaceCommand] = []
        let registry = MaskoSurfaceCommandRegistry()
        registry.register(ControlInteractionSurface.interactionSurfaceDefinition) {
            hostCommands.append($0)
            return true
        }
        let router = MaskoSurfaceCommandRouter(
            hotkeyManager: hotkeys,
            registry: registry
        )
        router.applySurfaceDecisions([
            decision(
                definition: ControlInteractionSurface.interactionSurfaceDefinition,
                isVisible: true,
                priority: 85,
                mode: .interrupt
            )
        ])

        XCTAssertTrue(router.route(.exit))
        XCTAssertEqual(hostCommands, [.exit])
    }

    func testUnhandledCommandPassesThroughWhenNoTargetExists() {
        let hotkeys = GlobalHotkeyManager()
        let router = MaskoSurfaceCommandRouter(
            hotkeyManager: hotkeys,
            registry: MaskoSurfaceCommandRegistry()
        )
        XCTAssertFalse(router.route(.confirm))
    }

    func testSuppressedMenuDoesNotConsumeEscape() {
        let hotkeys = GlobalHotkeyManager()
        let menu = AppMenuStore()
        menu.open(items: [.sessions])
        let registry = MaskoSurfaceCommandRegistry()
        let menuHandler = MaskoAppMenuSurfaceCommandHandler(
            store: menu,
            activate: { _ in },
            close: { menu.close() }
        )
        registry.register(AppMenuStore.surfaceDefinition) { menuHandler.handle($0) }
        let router = MaskoSurfaceCommandRouter(
            hotkeyManager: hotkeys,
            registry: registry
        )
        router.applySurfaceDecisions([
            decision(
                definition: AppMenuStore.surfaceDefinition,
                isVisible: false,
                priority: 90,
                mode: .interrupt
            )
        ])

        XCTAssertFalse(router.route(.exit))
        XCTAssertTrue(menu.isActive)
    }

    func testHighestRankedVisibleSurfaceOwnsCommandsWithoutFeatureOrdering() {
        let hotkeys = GlobalHotkeyManager()
        let registry = MaskoSurfaceCommandRegistry()
        var routedSurfaceIDs: [String] = []
        for definition in [
            ControlInteractionSurface.toastSurfaceDefinition,
            ControlInteractionSurface.interactionSurfaceDefinition
        ] {
            registry.register(definition) { _ in
                routedSurfaceIDs.append(definition.id)
                return true
            }
        }
        let router = MaskoSurfaceCommandRouter(
            hotkeyManager: hotkeys,
            registry: registry
        )
        router.applySurfaceDecisions([
            decision(
                definition: ControlInteractionSurface.toastSurfaceDefinition,
                isVisible: true,
                priority: 55
            ),
            decision(
                definition: ControlInteractionSurface.interactionSurfaceDefinition,
                isVisible: true,
                priority: 85,
                mode: .interrupt
            )
        ])

        XCTAssertTrue(router.route(.confirm))
        XCTAssertEqual(routedSurfaceIDs, [ControlInteractionSurface.interactionSurfaceDefinition.id])
        XCTAssertEqual(hotkeys.activeSurfaceCommandID, ControlInteractionSurface.interactionSurfaceDefinition.id)
    }

    func testRegistrationRetainsMenuCommandHandlerForRouteLifetime() {
        let hotkeys = GlobalHotkeyManager()
        let menu = AppMenuStore()
        menu.open(items: [.changeMascot, .sessions])
        let registration: MaskoSurfaceCommandRegistration = {
            let handler = MaskoAppMenuSurfaceCommandHandler(
                store: menu,
                activate: { _ in },
                close: { menu.close() }
            )
            return handler.surfaceCommandRegistration
        }()
        let registry = MaskoSurfaceCommandRegistry()
        registry.register(registration)
        let router = MaskoSurfaceCommandRouter(
            hotkeyManager: hotkeys,
            registry: registry
        )
        router.applySurfaceDecisions([
            decision(
                definition: AppMenuStore.surfaceDefinition,
                isVisible: true,
                priority: 90,
                mode: .interrupt
            )
        ])

        XCTAssertTrue(router.route(.next))
        XCTAssertEqual(menu.selectedIndex, 1)
        XCTAssertTrue(router.route(.previous))
        XCTAssertEqual(menu.selectedIndex, 0)
    }

    private func decision(
        definition: MaskoSurfaceDefinition,
        isVisible: Bool,
        priority: Double = 1,
        mode: MaskoAppSurfaceAttentionMode = .background
    ) -> MaskoSurfaceParticipantDecision {
        let participant = MaskoSurfaceParticipant(
            id: definition.id,
            frame: .zero,
            priority: priority,
            archetype: definition.archetype,
            mode: mode
        )
        return MaskoSurfaceParticipantDecision(
            participant: participant,
            isVisible: isVisible,
            visibilityReason: isVisible ? nil : "mode-preempted",
            blockerId: isVisible ? nil : "other"
        )
    }
}
