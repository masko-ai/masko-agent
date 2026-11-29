import AppKit
import XCTest
@testable import masko

@MainActor
final class MascotOverlayPanelInteractionCoordinatorTests: XCTestCase {
    func testMascotAndHostPanelsRouteRightClickToHost() {
        let events = PanelInteractionEventRecorder()
        let coordinator = makeCoordinator(
            events: events,
            installOriginProvider: { _ in }
        )
        let mascotPanel = PanelInteractionTargetSpy(frame: NSRect(x: 10, y: 20, width: 30, height: 40))
        let hostPanel = PanelInteractionTargetSpy(frame: NSRect(x: 70, y: 80, width: 90, height: 20))

        coordinator.wireMascotPanel(mascotPanel)
        coordinator.wireOverlayHostPanel(hostPanel)
        mascotPanel.onRightClick?(CGPoint(x: 1, y: 2))
        hostPanel.onRightClick?(CGPoint(x: 3, y: 4))

        XCTAssertEqual(events.values, [
            "contextMenu:1.0,2.0",
            "contextMenu:3.0,4.0",
        ])
    }

    func testMascotPanelDragRoutesPhysicsAndObserverHooks() {
        let events = PanelInteractionEventRecorder()
        let coordinator = makeCoordinator(events: events)
        let mascotPanel = PanelInteractionTargetSpy(
            frame: NSRect(x: 10, y: 20, width: 30, height: 40),
            onGrabPresentationChange: { active in
                events.values.append("grabPresentation:\(active)")
            }
        )

        coordinator.wireMascotPanel(mascotPanel)
        mascotPanel.onDragBegan?()
        mascotPanel.onDragEnded?(CGPoint(x: 90, y: 100))

        XCTAssertEqual(events.values, [
            "installProvider",
            "movementBegin",
            "grabPresentation:true",
            "observerBegin",
            "grabPresentation:false",
            "observerEnd:90.0,100.0",
            "movementEnd:10.0,20.0,flick(1.0)",
        ])
    }

    func testMascotPanelInstallsLiveOriginProvider() {
        var originProvider: (() -> CGPoint?)?
        let coordinator = makeCoordinator(
            installOriginProvider: { originProvider = $0 }
        )
        let mascotPanel = PanelInteractionTargetSpy(frame: NSRect(x: 10, y: 20, width: 30, height: 40))

        coordinator.wireMascotPanel(mascotPanel)
        XCTAssertEqual(originProvider?(), CGPoint(x: 10, y: 20))

        mascotPanel.frame = NSRect(x: 44, y: 55, width: 30, height: 40)

        XCTAssertEqual(originProvider?(), CGPoint(x: 44, y: 55))
    }

    func testMascotPanelInstallsLiveHoverContextProvider() {
        var hoverContextProvider: (() -> MascotHoverContext?)?
        let coordinator = makeCoordinator(
            installHoverContextProvider: { hoverContextProvider = $0 }
        )
        let mascotPanel = PanelInteractionTargetSpy(frame: NSRect(x: 10, y: 20, width: 30, height: 40))

        coordinator.wireMascotPanel(mascotPanel)
        XCTAssertEqual(hoverContextProvider?()?.diagnostics["panel"] as? String, "initial")

        mascotPanel.hoverContext = MascotHoverContext(
            isInsideInteractiveRegion: false,
            diagnostics: ["panel": "updated"]
        )

        let updated = hoverContextProvider?()
        XCTAssertEqual(updated?.isInsideInteractiveRegion, false)
        XCTAssertEqual(updated?.diagnostics["panel"] as? String, "updated")
    }

    private func makeCoordinator(
        events: PanelInteractionEventRecorder = PanelInteractionEventRecorder(),
        installOriginProvider: MascotOverlayPanelInteractionCoordinator.OriginProviderInstaller? = nil,
        installHoverContextProvider: MascotOverlayPanelInteractionCoordinator.HoverContextProviderInstaller? = nil
    ) -> MascotOverlayPanelInteractionCoordinator {
        MascotOverlayPanelInteractionCoordinator(
            openQuickActions: { point in
                events.values.append("contextMenu:\(point.x),\(point.y)")
            },
            installOriginProvider: installOriginProvider ?? { _ in
                events.values.append("installProvider")
            },
            installHoverContextProvider: installHoverContextProvider ?? { _ in },
            beginMovementDrag: {
                events.values.append("movementBegin")
            },
            notifyDragBegan: {
                events.values.append("observerBegin")
            },
            endMovementDrag: { origin, intent in
                events.values.append("movementEnd:\(origin.x),\(origin.y),\(intent.label)")
            },
            notifyDragEnded: { origin in
                events.values.append("observerEnd:\(origin.x),\(origin.y)")
                return .flick(direction: CGVector(dx: 3, dy: 4), strength: 1)
            }
        )
    }
}

private extension DragReleaseIntent {
    var label: String {
        switch self {
        case .place:
            return "place"
        case .flick(_, let strength):
            return "flick(\(strength))"
        }
    }
}

@MainActor
private final class PanelInteractionTargetSpy: MascotOverlayPanelInteractionTarget {
    var frame: NSRect
    var onRightClick: ((NSPoint) -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragEnded: ((NSPoint) -> Void)?
    var onMouseDownRejected: (() -> Void)?
    var hoverContext = MascotHoverContext(isInsideInteractiveRegion: true, diagnostics: ["panel": "initial"])
    private let onGrabPresentationChange: (Bool) -> Void

    init(frame: NSRect, onGrabPresentationChange: @escaping (Bool) -> Void = { _ in }) {
        self.frame = frame
        self.onGrabPresentationChange = onGrabPresentationChange
    }

    var panelFrameForInteraction: NSRect {
        frame
    }

    func hoverContextForInteraction() -> MascotHoverContext {
        hoverContext
    }

    func setGrabPresentationActive(_ active: Bool) {
        onGrabPresentationChange(active)
    }
}

private final class PanelInteractionEventRecorder {
    var values: [String] = []
}
