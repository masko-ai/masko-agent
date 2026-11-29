import AppKit
import SwiftUI

@MainActor
final class MascotOverlayPanelInstallCoordinator {
    typealias PanelFactory = @MainActor (NSRect) -> OverlayPanel
    typealias WindowDelegator = @MainActor (OverlayPanel) -> Void

    struct Spec {
        let rect: NSRect
        var isMovableByWindowBackground: Bool?
        var opacity: CGFloat?
        var parentPanel: OverlayPanel?
        var beforeShow: ((OverlayPanel) -> Void)?

        init(
            rect: NSRect,
            isMovableByWindowBackground: Bool? = nil,
            opacity: CGFloat? = nil,
            parentPanel: OverlayPanel? = nil,
            beforeShow: ((OverlayPanel) -> Void)? = nil
        ) {
            self.rect = rect
            self.isMovableByWindowBackground = isMovableByWindowBackground
            self.opacity = opacity
            self.parentPanel = parentPanel
            self.beforeShow = beforeShow
        }
    }

    private let makePanel: PanelFactory
    private let delegateWindow: WindowDelegator

    init(
        makePanel: @escaping PanelFactory = { OverlayPanel(contentRect: $0) },
        delegateWindow: @escaping WindowDelegator = { SkyLightOperator.shared.delegateWindow($0) }
    ) {
        self.makePanel = makePanel
        self.delegateWindow = delegateWindow
    }

    func install<Content: View>(
        content: Content,
        spec: Spec
    ) -> OverlayPanel {
        let controller = TransparentHostingController(rootView: content)
        return install(controller: controller, spec: spec)
    }

    func install<Content: View>(
        controller: TransparentHostingController<Content>,
        spec: Spec
    ) -> OverlayPanel {
        controller.sizingOptions = []

        let panel = makePanel(spec.rect)
        if let isMovableByWindowBackground = spec.isMovableByWindowBackground {
            panel.isMovableByWindowBackground = isMovableByWindowBackground
        }
        if let opacity = spec.opacity {
            panel.alphaValue = opacity
        }

        panel.contentView = controller.view
        panel.contentViewController = controller

        spec.beforeShow?(panel)
        panel.orderFrontRegardless()
        delegateWindow(panel)
        spec.parentPanel?.addChildWindow(panel, ordered: .above)

        return panel
    }
}
