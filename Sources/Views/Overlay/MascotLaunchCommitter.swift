import Foundation

@MainActor
final class MascotLaunchCommitter {
    typealias PanelSetEffect = (MascotOverlayPanelSet) -> Void
    typealias ObserverEffect = (OverlayPanel, Bool) -> Void
    typealias PanelEffect = (OverlayPanel) -> Void
    typealias Effect = () -> Void

    private let setPanelSet: PanelSetEffect
    private let markActive: Effect
    private let applyAppearance: Effect
    private let markActivated: Effect
    private let installObservers: ObserverEffect
    private let scheduleRepair: PanelEffect

    init(
        setPanelSet: @escaping PanelSetEffect,
        markActive: @escaping Effect,
        applyAppearance: @escaping Effect,
        markActivated: @escaping Effect,
        installObservers: @escaping ObserverEffect,
        scheduleRepair: @escaping PanelEffect
    ) {
        self.setPanelSet = setPanelSet
        self.markActive = markActive
        self.applyAppearance = applyAppearance
        self.markActivated = markActivated
        self.installObservers = installObservers
        self.scheduleRepair = scheduleRepair
    }

    func commit(_ runtime: MascotLaunchCommit) {
        setPanelSet(runtime.panelSet)
        markActive()
        applyAppearance()
        markActivated()
        installObservers(runtime.observerPanel, true)
        scheduleRepair(runtime.observerPanel)
    }
}
