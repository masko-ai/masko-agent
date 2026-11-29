import Foundation

@MainActor
final class MascotOverlayRuntimeControlCoordinator: MascotOverlayRuntimeSurface {
    typealias RuntimeProvider = () -> MascotPlayerRuntime?
    typealias ConfigProvider = () -> MaskoAnimationConfig?
    typealias BoolProvider = () -> Bool
    typealias AutoHideEffect = (Bool) -> Void

    private let runtime: RuntimeProvider
    private let config: ConfigProvider
    private let isAnySessionWorking: BoolProvider
    private let updateAutoHide: AutoHideEffect

    /// The values the arbiter holds on now (not one-offs), with the request
    /// that holds each. A new player gets them before its first frame, so
    /// it starts in the pose of the moment: the arbiter does not publish
    /// again when the same mascot is rebuilt (a release update, a wake from
    /// snooze).
    private var heldValues: [String: MascotOverlayInputUpdate] = [:]
    private var heldValueOrder: [String] = []
    private var lastPayload: MascotBehaviorPayload?

    init(
        runtime: @escaping RuntimeProvider,
        config: @escaping ConfigProvider,
        isAnySessionWorking: @escaping BoolProvider,
        updateAutoHide: @escaping AutoHideEffect
    ) {
        self.runtime = runtime
        self.config = config
        self.isAnySessionWorking = isAnySessionWorking
        self.updateAutoHide = updateAutoHide
    }

    func handleEventTrigger(_ trigger: MascotRuntimeEventTrigger) {
        refreshMascotInputSnapshot()
        runtime()?.setAgentEventTrigger(trigger.name)
    }

    func setMascotInput(
        name: String,
        value: ConditionValue,
        loopExitMode: MascotBehaviorLoopExitMode = .afterLoop,
        routingPolicy: MascotRoutingPolicy? = nil,
        payload: MascotBehaviorPayload? = nil,
        options: MascotOverlayInputOptions = MascotOverlayInputOptions()
    ) {
        remember([MascotOverlayInputUpdate(name: name, value: value, lifetime: options.inputLifetime)], payload: payload)
        runtime()?.setResolvedInput(
            name: name,
            value: value,
            loopExitMode: loopExitMode,
            routingPolicy: routingPolicy,
            payload: payload,
            options: options
        )
    }

    func setMascotInputs(
        _ updates: [MascotOverlayInputUpdate],
        evaluationInputName: String,
        loopExitMode: MascotBehaviorLoopExitMode,
        routingPolicy: MascotRoutingPolicy?,
        payload: MascotBehaviorPayload?,
        options: MascotOverlayInputOptions
    ) {
        remember(
            updates.map { update in
                var update = update
                if update.lifetime == nil, update.name == evaluationInputName {
                    update.lifetime = options.inputLifetime
                }
                return update
            },
            payload: payload
        )
        runtime()?.setResolvedInputs(
            updates,
            evaluationInputName: evaluationInputName,
            loopExitMode: loopExitMode,
            routingPolicy: routingPolicy,
            payload: payload,
            options: options
        )
    }

    /// Hands a new player the values the arbiter holds now, as one frame.
    func runtimeDidAttach(_ attached: MascotPlayerRuntime) {
        let updates = heldValueOrder.compactMap { heldValues[$0] }
        guard !updates.isEmpty else { return }
        attached.setResolvedInputs(
            updates,
            evaluationInputName: updates.first?.name ?? MascotBehaviorFamily.rest.inputName,
            loopExitMode: .afterLoop,
            routingPolicy: nil,
            payload: lastPayload,
            options: MascotOverlayInputOptions()
        )
    }

    private func remember(_ updates: [MascotOverlayInputUpdate], payload: MascotBehaviorPayload?) {
        lastPayload = payload
        for update in updates {
            let isHeldOn: Bool
            switch update.value {
            case .bool(let on): isHeldOn = on && update.lifetime != .pulse
            case .number: isHeldOn = update.lifetime != .pulse
            }
            if isHeldOn {
                if heldValues.updateValue(update, forKey: update.name) == nil {
                    heldValueOrder.append(update.name)
                }
            } else if heldValues.removeValue(forKey: update.name) != nil {
                heldValueOrder.removeAll { $0 == update.name }
            }
        }
    }

    func refreshMascotInputSnapshot() {
        updateAutoHide(isAnySessionWorking())
    }

    func supportsMascotInput(_ name: String) -> Bool {
        guard let config = config() else { return false }
        return Self.config(config, supportsInput: name)
    }

    func isMascotReactionPending(requestId: String) -> Bool {
        runtime()?.isReactionPending(requestId: requestId) ?? false
    }

    private static func config(_ config: MaskoAnimationConfig, supportsInput name: String) -> Bool {
        MascotCanvasInput.names(in: config).contains(name)
    }
}
