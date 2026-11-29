import AppKit
import SwiftUI
import XCTest
@testable import masko

@MainActor
final class MascotOverlayPanelInstallCoordinatorTests: XCTestCase {
    func testInstallCreatesPanelAndInstallsHostedContent() {
        let delegator = PanelInstallDelegatorSpy()
        let coordinator = MascotOverlayPanelInstallCoordinator(delegateWindow: delegator.delegate)
        let controller = TransparentHostingController(rootView: Text("Mascot"))

        let panel = coordinator.install(
            controller: controller,
            spec: MascotOverlayPanelInstallCoordinator.Spec(
                rect: NSRect(x: 10, y: 20, width: 120, height: 80),
                opacity: 0.42
            )
        )
        defer { panel.close() }

        XCTAssertEqual(panel.frame, NSRect(x: 10, y: 20, width: 120, height: 80))
        XCTAssertEqual(panel.alphaValue, 0.42)
        XCTAssertTrue(panel.contentView === controller.view)
        XCTAssertTrue(panel.contentViewController === controller)
        XCTAssertEqual(controller.sizingOptions, [])
        XCTAssertTrue(delegator.panels.first === panel)
        XCTAssertFalse(panel.canBecomeKey)
    }

    func testInstallAppliesMovabilityAndChildRelationship() {
        let delegator = PanelInstallDelegatorSpy()
        let coordinator = MascotOverlayPanelInstallCoordinator(delegateWindow: delegator.delegate)
        let parent = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200))

        let child = coordinator.install(
            content: Text("HUD"),
            spec: MascotOverlayPanelInstallCoordinator.Spec(
                rect: NSRect(x: 20, y: 220, width: 160, height: 40),
                isMovableByWindowBackground: false,
                parentPanel: parent
            )
        )
        defer {
            parent.removeChildWindow(child)
            child.close()
            parent.close()
        }

        XCTAssertFalse(child.isMovableByWindowBackground)
        XCTAssertTrue(parent.childWindows?.contains(child) == true)
        XCTAssertTrue(delegator.panels.first === child)
    }

    func testBeforeShowRunsBeforeDelegation() {
        let delegator = PanelInstallDelegatorSpy()
        let coordinator = MascotOverlayPanelInstallCoordinator(delegateWindow: delegator.delegate)

        let panel = coordinator.install(
            content: Text("Mascot"),
            spec: MascotOverlayPanelInstallCoordinator.Spec(
                rect: NSRect(x: 0, y: 0, width: 120, height: 120),
                beforeShow: { panel in
                    panel.onRightClick = { _ in }
                }
            )
        )
        defer { panel.close() }

        XCTAssertEqual(delegator.rightClickWasInstalledAtDelegation, [true])
    }

    func testPointerOnlyPanelCannotTakeFocusFromInteractiveSurface() throws {
        try skipUnlessKeyWindowsWork()
        let focusedPanel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80))
        focusedPanel.allowsKeyboardFocus = true
        let pointerPanel = OverlayPanel(contentRect: NSRect(x: 140, y: 0, width: 120, height: 80))
        defer {
            pointerPanel.close()
            focusedPanel.close()
        }

        focusedPanel.makeKeyAndOrderFront(nil)
        XCTAssertTrue(focusedPanel.isKeyWindow)

        pointerPanel.makeKeyAndOrderFront(nil)

        XCTAssertFalse(pointerPanel.isKeyWindow)
        XCTAssertTrue(focusedPanel.isKeyWindow)
    }
}

@MainActor
private final class PanelInstallDelegatorSpy {
    var panels: [OverlayPanel] = []
    var rightClickWasInstalledAtDelegation: [Bool] = []

    func delegate(_ panel: OverlayPanel) {
        panels.append(panel)
        rightClickWasInstalledAtDelegation.append(panel.onRightClick != nil)
    }
}
