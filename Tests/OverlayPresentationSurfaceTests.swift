import Foundation
import Testing
@testable import masko

@Suite("OverlayPresentationSurface")
@MainActor
struct OverlayPresentationSurfaceTests {
    @Test("presentation surface groups overlay panel actions behind one port")
    func presentationSurfaceGroupsPanelActions() {
        let surface = PresentationSurfaceSpy()
        let askId = UUID()

        surface.showExpandedPermission()
        surface.showExpandedAsk(id: askId)
        surface.showSessionSwitcher()
        surface.updateSessionSwitcher()
        surface.dismissSessionSwitcher()
        surface.repositionForToast()

        #expect(surface.actions == [
            "showExpandedPermission",
            "showExpandedAsk:\(askId.uuidString)",
            "showSessionSwitcher",
            "updateSessionSwitcher",
            "dismissSessionSwitcher",
            "repositionForToast",
        ])
    }
}

@MainActor
private final class PresentationSurfaceSpy: OverlayPresentationSurface {
    private(set) var actions: [String] = []
    var isExpandedInteractionActive: Bool { false }

    func showExpandedPermission() {
        actions.append("showExpandedPermission")
    }

    func showExpandedAsk(id: UUID) {
        actions.append("showExpandedAsk:\(id.uuidString)")
    }

    func showSessionSwitcher() {
        actions.append("showSessionSwitcher")
    }

    func updateSessionSwitcher() {
        actions.append("updateSessionSwitcher")
    }

    func dismissSessionSwitcher() {
        actions.append("dismissSessionSwitcher")
    }

    func repositionForToast() {
        actions.append("repositionForToast")
    }
}
