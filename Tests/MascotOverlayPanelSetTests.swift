import AppKit
import XCTest
@testable import masko

@MainActor
final class MascotOverlayPanelSetTests: XCTestCase {
    func testApplyAppearanceAppliesToAllMascotPanels() {
        let panels = PanelSetSpies()
        let panelSet = panels.makePanelSet()
        let appearance = NSAppearance(named: .darkAqua)

        panelSet.applyAppearance(appearance)

        XCTAssertTrue(panels.allSatisfy { $0.appearance === appearance })
    }

    func testReassertOrdersMascotAndPermissionWhenNotExpanded() {
        let panels = PanelSetSpies()
        let panelSet = panels.makePanelSet()

        panelSet.reassert(isExpandedPresentationActive: false)

        XCTAssertEqual(panels.mascot.level, .screenSaver)
        XCTAssertEqual(panels.permission.level, .screenSaver)
        XCTAssertEqual(panels.mascot.events, ["front"])
        XCTAssertEqual(panels.permission.events, ["front"])
    }

    func testReassertLeavesPermissionHiddenDuringExpandedPresentation() {
        let panels = PanelSetSpies()
        let panelSet = panels.makePanelSet()

        panelSet.reassert(isExpandedPresentationActive: true)

        XCTAssertEqual(panels.mascot.events, ["front"])
        XCTAssertEqual(panels.permission.events, [])
    }

    func testCloseClosesPermissionThenMascotAndClearsConcreteReferences() {
        let panels = PanelSetSpies()
        let panelSet = panels.makePanelSet()

        panelSet.close()

        XCTAssertEqual(panels.closeOrder, ["permission", "mascot"])
        XCTAssertNil(panelSet.mascotPanel)
        XCTAssertNil(panelSet.permissionPanel)
    }
}

@MainActor
private final class PanelSetSpies {
    let closeOrderRecorder = CloseOrderRecorder()
    lazy var mascot = PanelSetPanelSpy(name: "mascot", closeOrderRecorder: closeOrderRecorder)
    lazy var permission = PanelSetPanelSpy(name: "permission", closeOrderRecorder: closeOrderRecorder)

    var closeOrder: [String] {
        closeOrderRecorder.names
    }

    func allSatisfy(_ predicate: (PanelSetPanelSpy) -> Bool) -> Bool {
        [mascot, permission].allSatisfy(predicate)
    }

    func makePanelSet() -> MascotOverlayPanelSet {
        MascotOverlayPanelSet(
            mascotPresenter: mascot,
            permissionPresenter: permission
        )
    }
}

@MainActor
private final class CloseOrderRecorder {
    var names: [String] = []
}

@MainActor
private final class PanelSetPanelSpy: MascotOverlayPanelPresenting {
    let name: String
    let closeOrderRecorder: CloseOrderRecorder
    var appearance: NSAppearance?
    var level: NSWindow.Level = .normal
    var alphaValue: CGFloat = 1
    var events: [String] = []

    init(name: String, closeOrderRecorder: CloseOrderRecorder) {
        self.name = name
        self.closeOrderRecorder = closeOrderRecorder
    }

    func orderFrontRegardless() {
        events.append("front")
    }

    func orderOut(_ sender: Any?) {
        events.append("out")
    }

    func close() {
        closeOrderRecorder.names.append(name)
    }
}
