import AppKit
import XCTest
@testable import masko

final class MaskoSurfaceShortcutMapperTests: XCTestCase {
    private let configuration = MaskoSurfaceShortcutConfiguration(
        cardShortcutsEnabled: true,
        shiftModifier: CGEventFlags.maskShift.rawValue,
        digitModifiers: CGEventFlags.maskControl.rawValue,
        focusKeyCode: 46,
        focusModifiers: CGEventFlags.maskControl.rawValue,
        confirmKeyCode: 36,
        confirmModifiers: CGEventFlags.maskControl.rawValue,
        dismissKeyCode: 53,
        dismissModifiers: CGEventFlags.maskControl.rawValue,
        expandKeyCode: 35,
        expandModifiers: CGEventFlags.maskControl.rawValue,
        collapseKeyCode: 37,
        collapseModifiers: CGEventFlags.maskControl.rawValue
    )

    func testMenuMappingContainsOnlyMenuCommands() {
        let policy = AppMenuStore.surfaceDefinition.shortcuts
        XCTAssertEqual(command(124, 0, policy), .next)
        XCTAssertEqual(command(123, 0, policy), .previous)
        XCTAssertEqual(command(48, CGEventFlags.maskShift.rawValue, policy), .previous)
        XCTAssertEqual(command(36, 0, policy), .confirm)
        XCTAssertEqual(command(53, 0, policy), .exit)
        XCTAssertNil(command(36, CGEventFlags.maskControl.rawValue, policy))
    }

    func testRequestProtectsPlainEscapeAndMapsConfiguredCommands() {
        let request = ControlInteractionSurface.interactionSurfaceDefinition.shortcuts
        XCTAssertNil(command(53, 0, request))
        XCTAssertEqual(command(53, CGEventFlags.maskControl.rawValue, request), .exit)
        XCTAssertEqual(command(18, CGEventFlags.maskControl.rawValue, request), .select(0))
        XCTAssertEqual(command(35, CGEventFlags.maskControl.rawValue, request), .expand)
        XCTAssertEqual(command(37, CGEventFlags.maskControl.rawValue, request), .collapse)
    }

    func testToastAndSessionMappingShareTheSameConfiguration() {
        XCTAssertEqual(command(53, 0, ControlInteractionSurface.toastSurfaceDefinition.shortcuts), .exit)
        XCTAssertEqual(
            command(36, CGEventFlags.maskControl.rawValue, ControlInteractionSurface.toastSurfaceDefinition.shortcuts),
            .confirm
        )
        XCTAssertEqual(command(125, 0, SessionSwitcherStore.surfaceDefinition.shortcuts), .next)
        XCTAssertEqual(
            command(36, CGEventFlags.maskControl.rawValue, SessionSwitcherStore.surfaceDefinition.shortcuts),
            .confirm
        )
    }

    private func command(
        _ keyCode: Int64,
        _ modifiers: UInt64,
        _ policy: MaskoSurfaceShortcutPolicy
    ) -> MaskoSurfaceCommand? {
        MaskoSurfaceShortcutMapper.command(
            keyCode: keyCode,
            modifiers: modifiers,
            policy: policy,
            configuration: configuration
        )
    }
}

@MainActor
final class GlobalHotkeyLocalRouteTests: XCTestCase {
    func testOnlyAKeyPanelWithALocalRouteSuppressesGlobalRouting() {
        let manager = GlobalHotkeyManager()
        let panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100))

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: panel)
        XCTAssertFalse(manager.shared.hasLocalCommandWindow())

        panel.onKeyDown = { _ in false }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: panel)
        XCTAssertTrue(manager.shared.hasLocalCommandWindow())

        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        XCTAssertFalse(manager.shared.hasLocalCommandWindow())
    }

    func testLocalRouteOnlyGetsFirstRefusalForTheSameLogicalSurface() {
        let manager = GlobalHotkeyManager()
        let panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100))
        panel.onKeyDown = { _ in false }
        panel.commandSurfaceID = "app:editor"

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: panel)
        manager.shared.setActiveCommandSurface("host.app-menu")
        XCTAssertFalse(manager.shared.localRouteOwnsActiveCommand())

        manager.shared.setActiveCommandSurface("app:editor")
        XCTAssertTrue(manager.shared.localRouteOwnsActiveCommand())
    }

    func testModalRouteIsMarkedInTheEventTapSnapshot() {
        let manager = GlobalHotkeyManager()
        manager.setSurfaceCommandRoute(MaskoSurfaceCommandRoute(
            surfaceID: "water:reminder",
            keyboardPolicy: .passive,
            shortcutScope: .visible,
            shortcutPolicy: [.exit, .unmodifiedExit]
        ))

        XCTAssertFalse(manager.shared.surfaceCommandIsModal)

        manager.setSurfaceCommandRoute(MaskoSurfaceCommandRoute(
            surfaceID: "breathe:dial",
            keyboardPolicy: .modal,
            shortcutScope: .modal,
            shortcutPolicy: [.exit, .unmodifiedExit]
        ))

        XCTAssertTrue(manager.shared.surfaceCommandIsModal)
    }
}

@MainActor
final class SurfaceDecisionAuthorityTests: XCTestCase {
    func testUnknownParticipantIsNotVisible() {
        let store = MaskoSurfaceDecisionStore()
        XCTAssertFalse(store.isVisible("missing"))
    }
}

@MainActor
final class StatsSurfaceParticipationTests: XCTestCase {
    func testStatsInventoryChangesRequestArbitration() {
        let state = MascotOverlayDisplayState()
        var changes = 0
        state.onSurfaceParticipationChanged = { changes += 1 }

        state.setStatsVisible(!state.isStatsVisible)
        state.orderOutStatsForAutoHide()
        state.prepareStatsForAutoHideRestore()

        XCTAssertEqual(changes, 3)
    }
}
