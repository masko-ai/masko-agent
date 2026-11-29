import AppKit
import XCTest
@testable import masko

@MainActor
final class MascotLaunchCommitterTests: XCTestCase {
    func testCommitInstallsStateAndPostLaunchEffectsInOrder() {
        let runtime = LaunchCommitterRuntimeSpy()
        let coordinator = makeCommitter(runtime: runtime)
        let panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 120))
        defer { panel.close() }
        let panelSet = MascotOverlayPanelSet(mascotPanel: panel)

        coordinator.commit(
            MascotLaunchCommit(
                panelSet: panelSet,
                observerPanel: panel,
                runtime: nil,
                physicsEngine: nil
            )
        )

        XCTAssertTrue(runtime.panelSet === panelSet)
        XCTAssertTrue(runtime.isActive)
        XCTAssertTrue(runtime.markedActivated)
        XCTAssertEqual(runtime.observerPanels.count, 1)
        XCTAssertTrue(runtime.observerPanels.first?.panel === panel)
        XCTAssertEqual(runtime.observerPanels.first?.includesHUDReposition, true)
        XCTAssertTrue(runtime.repairedPanels.first === panel)
        XCTAssertEqual(runtime.events, [
            "setPanelSet",
            "active",
            "appearance",
            "activated",
            "observers:true",
            "repair",
        ])
    }

    private func makeCommitter(runtime: LaunchCommitterRuntimeSpy) -> MascotLaunchCommitter {
        MascotLaunchCommitter(
            setPanelSet: { panelSet in
                runtime.panelSet = panelSet
                runtime.events.append("setPanelSet")
            },
            markActive: {
                runtime.isActive = true
                runtime.events.append("active")
            },
            applyAppearance: {
                runtime.events.append("appearance")
            },
            markActivated: {
                runtime.markedActivated = true
                runtime.events.append("activated")
            },
            installObservers: { panel, includesHUDReposition in
                runtime.observerPanels.append((panel, includesHUDReposition))
                runtime.events.append("observers:\(includesHUDReposition)")
            },
            scheduleRepair: { panel in
                runtime.repairedPanels.append(panel)
                runtime.events.append("repair")
            }
        )
    }
}

@MainActor
private final class LaunchCommitterRuntimeSpy {
    var panelSet: MascotOverlayPanelSet?
    var isActive = false
    var markedActivated = false
    var observerPanels: [(panel: OverlayPanel, includesHUDReposition: Bool)] = []
    var repairedPanels: [OverlayPanel] = []
    var events: [String] = []
}
