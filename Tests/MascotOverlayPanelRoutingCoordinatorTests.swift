import AppKit
import XCTest
@testable import masko

@MainActor
final class MascotOverlayPanelRoutingCoordinatorTests: XCTestCase {
    func testApplyAppearanceTargetsMascotPanelSetAndAdditionalPanels() {
        let panels = PanelRoutingSpies()
        let panelSet = panels.makePanelSet()
        let expandedPanel = NSPanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        let contextPanel = NSPanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        let standalonePanel = NSPanel(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        let appearance = NSAppearance(named: .darkAqua)
        let coordinator = MascotOverlayPanelRoutingCoordinator(
            panelSet: { panelSet },
            additionalAppearancePanels: { [expandedPanel, contextPanel, nil, standalonePanel] },
            expandedPanel: { nil },
            isExpandedPresentationActive: { false }
        )

        coordinator.applyAppearance(appearance)

        XCTAssertTrue(panels.mascot.appearance === appearance)
        XCTAssertTrue(panels.permission.appearance === appearance)
        XCTAssertTrue(expandedPanel.appearance === appearance)
        XCTAssertTrue(contextPanel.appearance === appearance)
        XCTAssertTrue(standalonePanel.appearance === appearance)
    }

    func testReassertUsesExpandedPresentationState() {
        let panels = PanelRoutingSpies()
        let panelSet = panels.makePanelSet()
        let coordinator = MascotOverlayPanelRoutingCoordinator(
            panelSet: { panelSet },
            additionalAppearancePanels: { [] },
            expandedPanel: { nil },
            isExpandedPresentationActive: { true }
        )

        coordinator.reassertPanels()

        XCTAssertEqual(panels.mascot.events, ["front"])
        XCTAssertEqual(panels.permission.events, [])
    }

    func testRedelegateTargetsMascotAndExpandedPanels() throws {
        let mascotPanel = OverlayPanel(contentRect: NSRect(x: 1, y: 1, width: 10, height: 10))
        let permissionPanel = OverlayPanel(contentRect: NSRect(x: 3, y: 3, width: 10, height: 10))
        let expandedPanel = NSPanel(contentRect: NSRect(x: 4, y: 4, width: 10, height: 10), styleMask: [], backing: .buffered, defer: false)
        let panelSet = MascotOverlayPanelSet(
            mascotPanel: mascotPanel,
            permissionPanel: permissionPanel
        )
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            throw XCTSkip("No screen is available in this test environment")
        }
        var delegatedPanels: [NSPanel] = []
        let coordinator = MascotOverlayPanelRoutingCoordinator(
            panelSet: { panelSet },
            additionalAppearancePanels: { [] },
            expandedPanel: { expandedPanel },
            isExpandedPresentationActive: { false },
            delegateWindowToScreen: { panel, _ in delegatedPanels.append(panel) }
        )

        coordinator.redelegatePanels(to: screen)

        XCTAssertEqual(delegatedPanels.count, 3)
        XCTAssertTrue(delegatedPanels[0] === mascotPanel)
        XCTAssertTrue(delegatedPanels[1] === permissionPanel)
        XCTAssertTrue(delegatedPanels[2] === expandedPanel)
    }
}

@MainActor
private final class PanelRoutingSpies {
    let mascot = PanelRoutingSpy()
    let permission = PanelRoutingSpy()

    func makePanelSet() -> MascotOverlayPanelSet {
        MascotOverlayPanelSet(
            mascotPresenter: mascot,
            permissionPresenter: permission
        )
    }
}

@MainActor
private final class PanelRoutingSpy: MascotOverlayPanelPresenting {
    var appearance: NSAppearance?
    var level: NSWindow.Level = .normal
    var alphaValue: CGFloat = 1
    var events: [String] = []

    func orderFrontRegardless() {
        events.append("front")
    }

    func orderOut(_ sender: Any?) {}

    func close() {}
}
