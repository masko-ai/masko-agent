import AppKit

@MainActor
protocol MascotOverlayPanelPresenting: AnyObject {
    var appearance: NSAppearance? { get set }
    var level: NSWindow.Level { get set }
    var alphaValue: CGFloat { get set }

    func orderFrontRegardless()
    func orderOut(_ sender: Any?)
    func close()
}

extension OverlayPanel: MascotOverlayPanelPresenting {}

@MainActor
final class MascotOverlayPanelSet {
    private(set) var mascotPanel: OverlayPanel?
    private(set) var permissionPanel: OverlayPanel?
    /// Shared mascot-overlay host panel: a child window of the mascot panel,
    /// centered on the mascot so whichever `aroundMascot` overlay is active (the
    /// radial menu ring OR the breathing dial OR a future one) wraps around it.
    /// Transparent and click-through when no overlay is active. Lag-free rule:
    /// mascot-attached overlays live in this host or in native child windows;
    /// they must not follow Masko by recalculating frames on every drag tick.
    private(set) var overlayHostPanel: OverlayPanel?

    private let mascotPresenter: any MascotOverlayPanelPresenting
    private let permissionPresenter: (any MascotOverlayPanelPresenting)?
    private let overlayHostPresenter: (any MascotOverlayPanelPresenting)?

    convenience init(
        mascotPanel: OverlayPanel,
        permissionPanel: OverlayPanel? = nil,
        overlayHostPanel: OverlayPanel? = nil
    ) {
        self.init(
            mascotPanel: mascotPanel,
            permissionPanel: permissionPanel,
            overlayHostPanel: overlayHostPanel,
            mascotPresenter: mascotPanel,
            permissionPresenter: permissionPanel,
            overlayHostPresenter: overlayHostPanel
        )
    }

    init(
        mascotPanel: OverlayPanel? = nil,
        permissionPanel: OverlayPanel? = nil,
        overlayHostPanel: OverlayPanel? = nil,
        mascotPresenter: any MascotOverlayPanelPresenting,
        permissionPresenter: (any MascotOverlayPanelPresenting)? = nil,
        overlayHostPresenter: (any MascotOverlayPanelPresenting)? = nil
    ) {
        self.mascotPanel = mascotPanel
        self.permissionPanel = permissionPanel
        self.overlayHostPanel = overlayHostPanel
        self.mascotPresenter = mascotPresenter
        self.permissionPresenter = permissionPresenter
        self.overlayHostPresenter = overlayHostPresenter
    }

    var appearancePanels: [any MascotOverlayPanelPresenting] {
        [mascotPresenter, permissionPresenter, overlayHostPresenter].compactMap { $0 }
    }

    func applyAppearance(_ appearance: NSAppearance?) {
        for panel in appearancePanels {
            panel.appearance = appearance
        }
    }

    func reassert(isExpandedPresentationActive: Bool) {
        mascotPresenter.level = .screenSaver
        mascotPresenter.orderFrontRegardless()

        if let permissionPresenter, !isExpandedPresentationActive {
            permissionPresenter.level = .screenSaver
            permissionPresenter.orderFrontRegardless()
        }

        if let overlayHostPresenter {
            overlayHostPresenter.level = .screenSaver
            overlayHostPresenter.orderFrontRegardless()
        }
    }

    func redelegate(to screen: NSScreen, delegateWindow: (NSPanel, NSScreen) -> Void) {
        for panel in [mascotPanel, permissionPanel, overlayHostPanel].compactMap({ $0 }) {
            delegateWindow(panel, screen)
        }
    }

    func close() {
        overlayHostPresenter?.close()
        overlayHostPanel = nil

        permissionPresenter?.close()
        permissionPanel = nil

        mascotPresenter.close()
        mascotPanel = nil
    }
}
