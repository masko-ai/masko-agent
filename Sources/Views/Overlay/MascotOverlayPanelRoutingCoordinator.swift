import AppKit

@MainActor
final class MascotOverlayPanelRoutingCoordinator {
    typealias PanelSetProvider = () -> MascotOverlayPanelSet?
    typealias PanelsProvider = () -> [NSPanel?]
    typealias PanelProvider = () -> NSPanel?
    typealias ExpandedStateProvider = () -> Bool

    private let panelSet: PanelSetProvider
    private let additionalAppearancePanels: PanelsProvider
    private let expandedPanel: PanelProvider
    private let isExpandedPresentationActive: ExpandedStateProvider
    private let delegateWindowToScreen: (NSPanel, NSScreen) -> Void

    init(
        panelSet: @escaping PanelSetProvider,
        additionalAppearancePanels: @escaping PanelsProvider,
        expandedPanel: @escaping PanelProvider,
        isExpandedPresentationActive: @escaping ExpandedStateProvider,
        delegateWindowToScreen: @escaping (NSPanel, NSScreen) -> Void = {
            SkyLightOperator.shared.delegateWindow($0, to: $1)
        }
    ) {
        self.panelSet = panelSet
        self.additionalAppearancePanels = additionalAppearancePanels
        self.expandedPanel = expandedPanel
        self.isExpandedPresentationActive = isExpandedPresentationActive
        self.delegateWindowToScreen = delegateWindowToScreen
    }

    func applyAppearance(_ appearance: NSAppearance?) {
        panelSet()?.applyAppearance(appearance)
        for panel in additionalAppearancePanels() {
            panel?.appearance = appearance
        }
    }

    func reassertPanels() {
        panelSet()?.reassert(isExpandedPresentationActive: isExpandedPresentationActive())
    }

    func redelegatePanels(to screen: NSScreen) {
        panelSet()?.redelegate(to: screen, delegateWindow: delegateWindowToScreen)
        if let expandedPanel = expandedPanel() {
            delegateWindowToScreen(expandedPanel, screen)
        }
    }
}
