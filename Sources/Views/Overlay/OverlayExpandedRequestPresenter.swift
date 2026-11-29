import AppKit
import SwiftUI

@MainActor
protocol OverlayExpandedRequestPanelPresenting: AnyObject {
    var isMovableByWindowBackground: Bool { get set }
    var appearance: NSAppearance? { get set }
    var frame: NSRect { get }
    var nsPanel: NSPanel? { get }

    func setContent(_ content: AnyView)
    func orderFrontRegardless()
    func orderOut(_ sender: Any?)
    func close()
}

extension OverlayPanel: OverlayExpandedRequestPanelPresenting {
    var nsPanel: NSPanel? { self }

    func setContent(_ content: AnyView) {
        let controller = TransparentHostingController(rootView: content)
        contentView = controller.view
        contentViewController = controller
    }
}

@MainActor
final class OverlayExpandedRequestPresenter {
    typealias PanelFactory = @MainActor (NSRect) -> any OverlayExpandedRequestPanelPresenting
    typealias DelegateWindow = (NSPanel) -> Void

    private let makePanel: PanelFactory
    private(set) var panel: (any OverlayExpandedRequestPanelPresenting)?
    private var isVisible = false

    init(makePanel: @escaping PanelFactory = { OverlayPanel(contentRect: $0) }) {
        self.makePanel = makePanel
    }

    var isPresented: Bool {
        panel != nil
    }

    var nsPanel: NSPanel? {
        panel?.nsPanel
    }

    func present(
        content: AnyView,
        visibleFrame: NSRect,
        delegateWindow: DelegateWindow
    ) {
        if panel != nil {
            dismiss()
        }
        let newPanel = makePanel(Self.expandedPanelRect(in: visibleFrame))
        newPanel.isMovableByWindowBackground = true
        newPanel.appearance = NSAppearance.maskoOverlay
        newPanel.setContent(content)
        isVisible = false
        if let nsPanel = newPanel.nsPanel {
            delegateWindow(nsPanel)
        }
        panel = newPanel
    }

    /// Applies a layout verdict without ending the expanded-request lifecycle.
    func setVisible(_ visible: Bool) {
        guard visible != isVisible, let panel else { return }
        isVisible = visible
        if visible {
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
    }

    func dismiss() {
        panel?.close()
        panel = nil
        isVisible = false
    }

    private static func expandedPanelRect(in visibleFrame: NSRect) -> NSRect {
        let width = min(visibleFrame.width * 0.7, 800)
        let height = min(visibleFrame.height * 0.75, 600)
        return NSRect(
            x: visibleFrame.midX - width / 2,
            y: visibleFrame.midY - height / 2,
            width: width,
            height: height
        )
    }
}
