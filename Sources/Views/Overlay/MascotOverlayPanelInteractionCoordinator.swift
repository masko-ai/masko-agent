import AppKit

@MainActor
protocol MascotOverlayPanelInteractionTarget: AnyObject {
    var panelFrameForInteraction: NSRect { get }
    var onRightClick: ((NSPoint) -> Void)? { get set }
    var onDragBegan: (() -> Void)? { get set }
    var onDragEnded: ((NSPoint) -> Void)? { get set }
    var onMouseDownRejected: (() -> Void)? { get set }
    func hoverContextForInteraction() -> MascotHoverContext
    func setGrabPresentationActive(_ active: Bool)
}

extension OverlayPanel: MascotOverlayPanelInteractionTarget {
    var panelFrameForInteraction: NSRect {
        frame
    }
}

@MainActor
final class MascotOverlayPanelInteractionCoordinator {
    typealias QuickActionsEffect = (NSPoint) -> Void
    typealias OriginProviderInstaller = (@escaping () -> CGPoint?) -> Void
    typealias HoverContextProviderInstaller = (@escaping () -> MascotHoverContext?) -> Void
    typealias DragEndEffect = (CGPoint, DragReleaseIntent) -> Void
    typealias Effect = () -> Void
    typealias DragEndObserver = (CGPoint) -> DragReleaseIntent

    private let openQuickActions: QuickActionsEffect
    private let installOriginProvider: OriginProviderInstaller
    private let installHoverContextProvider: HoverContextProviderInstaller
    private let beginMovementDrag: Effect
    private let notifyDragBegan: Effect
    private let endMovementDrag: DragEndEffect
    private let notifyDragEnded: DragEndObserver
    private let notifyMouseDownRejected: Effect

    init(
        openQuickActions: @escaping QuickActionsEffect,
        installOriginProvider: @escaping OriginProviderInstaller,
        installHoverContextProvider: @escaping HoverContextProviderInstaller = { _ in },
        beginMovementDrag: @escaping Effect,
        notifyDragBegan: @escaping Effect,
        endMovementDrag: @escaping DragEndEffect,
        notifyDragEnded: @escaping DragEndObserver,
        notifyMouseDownRejected: @escaping Effect = {}
    ) {
        self.openQuickActions = openQuickActions
        self.installOriginProvider = installOriginProvider
        self.installHoverContextProvider = installHoverContextProvider
        self.beginMovementDrag = beginMovementDrag
        self.notifyDragBegan = notifyDragBegan
        self.endMovementDrag = endMovementDrag
        self.notifyDragEnded = notifyDragEnded
        self.notifyMouseDownRejected = notifyMouseDownRejected
    }

    /// Wire the shared space host so a right-click on interactive content
    /// toggles the quick actions dial. Hit testing remains renderer-owned.
    func wireOverlayHostPanel(_ panel: any MascotOverlayPanelInteractionTarget) {
        panel.onRightClick = { [openQuickActions] point in
            openQuickActions(point)
        }
    }

    func wireMascotPanel(_ panel: any MascotOverlayPanelInteractionTarget) {
        panel.onRightClick = { [openQuickActions] point in
            openQuickActions(point)
        }
        installOriginProvider { [weak panel] in
            panel?.panelFrameForInteraction.origin
        }
        installHoverContextProvider { [weak panel] in
            panel?.hoverContextForInteraction()
        }
        panel.onDragBegan = { [weak panel, beginMovementDrag, notifyDragBegan] in
            beginMovementDrag()
            panel?.setGrabPresentationActive(true)
            notifyDragBegan()
        }
        panel.onDragEnded = { [weak panel, endMovementDrag, notifyDragEnded] origin in
            panel?.setGrabPresentationActive(false)
            let releaseIntent = notifyDragEnded(origin)
            let logicalOrigin = panel?.panelFrameForInteraction.origin ?? origin
            endMovementDrag(logicalOrigin, releaseIntent)
        }
        panel.onMouseDownRejected = { [notifyMouseDownRejected] in
            notifyMouseDownRejected()
        }
    }
}
