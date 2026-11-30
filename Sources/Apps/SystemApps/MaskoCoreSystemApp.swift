import Foundation

/// First-party app for Masko's own desktop-level behavior.
///
/// Observers publish raw facts such as `interactive::grabbing`. This app owns
/// the business meaning and requests shared Control intents. The canvas still
/// sees only resolved behavior inputs, not desktop event details.
@MainActor
final class MaskoCoreSystemApp: MaskoSystemApp {
    static let appID = "masko-core"
    static let grabbingInputName = MascotRawInput.Interactive.grabbing
    static let droppedInputName = MascotRawInput.Interactive.dropped
    static let pickedUpInputName = MascotRawInput.Interactive.pickedUp
    static let hoveringInputName = MascotRawInput.Interactive.hovering
    static let heldShakingInputName = MascotRawInput.Interactive.heldShaking
    private static let pickupHapticKey = "pickup-threshold"
    private static let holdHapticKey = "pickup-hold"
    private static let hoverBehaviorKey = "hover"
    private static let noticeHoverAction = "noticeHover"
    // Above normal activity so hover can be seen, below direct touch/hold.
    private static let hoverNoticePriority = 62.0
    private static let heldContactPriority = 64.0
    private static let heldShakePriority = 74.0
    private static let dropReleasePriority = 70.0
    private static let dropReleaseTTL: TimeInterval = 2.5
    static let defaultHeldShakeEndSettleDelay: TimeInterval = 0.05

    let id = MaskoCoreSystemApp.appID
    private let hapticRepeatInterval: TimeInterval
    private let heldShakeEndSettleDelay: TimeInterval
    private let isContinuousGrabHapticsEnabled: () -> Bool
    private let makeHapticRepeatTask: @MainActor (TimeInterval, HapticsContext) -> Task<Void, Never>
    private var hapticRepeatTask: Task<Void, Never>?
    private var hasActiveGrabBehavior = false
    private var isHeldShaking = false
    private var heldShakeEndTask: Task<Void, Never>?
    private var activeHoverActionRequestId: String?

    init(
        hapticRepeatInterval: TimeInterval = 0.45,
        heldShakeEndSettleDelay: TimeInterval = MaskoCoreSystemApp.defaultHeldShakeEndSettleDelay,
        isContinuousGrabHapticsEnabled: @escaping () -> Bool = {
            UserDefaults.app.object(forKey: "mascotContinuousGrabHapticsEnabled") as? Bool ?? false
        },
        makeHapticRepeatTask: @escaping @MainActor (TimeInterval, HapticsContext) -> Task<Void, Never> = { interval, haptics in
            Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                    guard !Task.isCancelled else { break }
                    haptics.play(.confirm, key: holdHapticKey)
                }
            }
        }
    ) {
        self.hapticRepeatInterval = hapticRepeatInterval
        self.heldShakeEndSettleDelay = heldShakeEndSettleDelay
        self.isContinuousGrabHapticsEnabled = isContinuousGrabHapticsEnabled
        self.makeHapticRepeatTask = makeHapticRepeatTask
    }

    let subscriptions: [MaskoAppSubscription] = [
        .input(MaskoCoreSystemApp.grabbingInputName),
        .input(MaskoCoreSystemApp.droppedInputName),
        .input(MaskoCoreSystemApp.pickedUpInputName),
        .input(MaskoCoreSystemApp.hoveringInputName),
        .input(MaskoCoreSystemApp.heldShakingInputName),
    ]

    func start(context: AppRuntimeContext) throws {}

    func stop() {
        hasActiveGrabBehavior = false
        isHeldShaking = false
        heldShakeEndTask?.cancel()
        heldShakeEndTask = nil
        activeHoverActionRequestId = nil
        stopHapticRepeat()
    }

    func onInput(_ name: String, value: ConditionValue, context: AppRuntimeContext) {
        switch name {
        case Self.hoveringInputName where value.boolValue:
            requestPointerHover(context)
        case Self.hoveringInputName:
            clearPointerHover(context)
        case Self.grabbingInputName where value.boolValue:
            requestHeldContact(context, reason: "grab")
        case Self.grabbingInputName:
            requestReleaseRest(context)
            stopHapticRepeat()
        case Self.droppedInputName where value.boolValue:
            requestReleaseRest(context)
        case Self.pickedUpInputName where value.boolValue:
            requestHeldContact(context, reason: "pickup")
        case Self.heldShakingInputName where value.boolValue:
            requestHeldShake(context)
        case Self.heldShakingInputName:
            requestHeldShakeEnd(context)
        default:
            break
        }
    }

    private func requestPointerHover(_ context: AppRuntimeContext) {
        if context.mascot.supportsBehavior(.pointerHover) {
            logInteractionRoute("hover", target: MascotBehaviorFamily.pointerHover.inputName, supported: true)
            context.mascot.behavior(
                .pointerHover,
                priority: Self.hoverNoticePriority,
                mode: .exclusive,
                routingPolicy: MascotRoutingPolicy(delivery: .responsive, entry: .followPath),
                key: Self.hoverBehaviorKey
            )
            clearActiveHoverActionIfNeeded(context)
            return
        }

        guard context.mascot.supportsAction(Self.noticeHoverAction) else {
            logInteractionRoute("hover", target: MascotBehaviorFamily.pointerHover.inputName, supported: false)
            return
        }

        logInteractionRoute("hover", target: MascotCanvasInput.Action.inputName(for: Self.noticeHoverAction), supported: true)
        if activeHoverActionRequestId == nil {
            activeHoverActionRequestId = context.mascot.action(
                Self.noticeHoverAction,
                priority: Self.hoverNoticePriority,
                routing: MascotRoutingPolicy(delivery: .responsive, entry: .followPath)
            )
        }
    }

    private func clearPointerHover(_ context: AppRuntimeContext) {
        context.mascot.clearBehavior(key: Self.hoverBehaviorKey)
        clearActiveHoverActionIfNeeded(context)
    }

    private func clearActiveHoverActionIfNeeded(_ context: AppRuntimeContext) {
        guard let activeHoverActionRequestId else { return }
        context.mascot.clear(activeHoverActionRequestId)
        self.activeHoverActionRequestId = nil
    }

    private func requestHeldContact(_ context: AppRuntimeContext, reason: String) {
        guard !hasActiveGrabBehavior else { return }
        hasActiveGrabBehavior = true
        let heldFamily = MascotBehaviorFamily.heldContact
        logInteractionRoute(reason, target: heldFamily.inputName, supported: context.mascot.supportsBehavior(heldFamily))
        context.mascot.transaction { transaction in
            transaction.clearBehavior(key: "drop-release")
            _ = transaction.behavior(
                heldFamily,
                priority: Self.heldContactPriority,
                mode: .exclusive,
                routingPolicy: MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop),
                key: "grab"
            )
        }
        context.haptics.play(.confirm, key: Self.pickupHapticKey)
        if isContinuousGrabHapticsEnabled() {
            startHapticRepeat(context.haptics)
        }
    }

    private func requestHeldShake(_ context: AppRuntimeContext) {
        guard hasActiveGrabBehavior else { return }
        heldShakeEndTask?.cancel()
        heldShakeEndTask = nil
        isHeldShaking = true
        let supported = context.mascot.supportsBehavior(.heldShake)
        logInteractionRoute(
            "heldShake",
            target: MascotBehaviorFamily.heldShake.inputName,
            supported: supported
        )
        // Always submit the semantic request. Capability projection happens
        // after arbitration, where a missing winning behavior can be observed
        // by the suggestion layer without changing the arbiter's decision.
        context.mascot.behavior(
            .heldShake,
            priority: Self.heldShakePriority,
            mode: .exclusive,
            routingPolicy: MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop),
            key: "grab-shake"
        )
    }

    private func requestHeldShakeEnd(_ context: AppRuntimeContext) {
        isHeldShaking = false
        guard hasActiveGrabBehavior else { return }
        heldShakeEndTask?.cancel()
        let delay = heldShakeEndSettleDelay
        heldShakeEndTask = Task { @MainActor [weak self, context] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.heldShakeEndTask = nil
            guard self.hasActiveGrabBehavior, !self.isHeldShaking else { return }
            self.requestHeldContactAfterSettledShakeEnd(context)
        }
    }

    /// Waits for a pending shake end to settle (tests).
    func settlePendingShakeEnd() async {
        await heldShakeEndTask?.value
    }

    private func requestHeldContactAfterSettledShakeEnd(_ context: AppRuntimeContext) {
        let heldFamily = MascotBehaviorFamily.heldContact
        logInteractionRoute("heldShakeEnd", target: heldFamily.inputName, supported: context.mascot.supportsBehavior(heldFamily))
        context.mascot.transaction { transaction in
            transaction.clearBehavior(key: "grab-shake")
            _ = transaction.behavior(
                heldFamily,
                priority: Self.heldContactPriority,
                mode: .exclusive,
                routingPolicy: MascotRoutingPolicy(delivery: .responsive, entry: .startEntryTransition),
                key: "grab"
            )
        }
    }

    private func logInteractionRoute(_ event: String, target: String, supported: Bool) {
        print("[masko-core] interaction \(event) -> \(target) supported=\(supported)")
    }

    private func requestReleaseRest(_ context: AppRuntimeContext) {
        guard hasActiveGrabBehavior else { return }
        hasActiveGrabBehavior = false
        isHeldShaking = false
        heldShakeEndTask?.cancel()
        heldShakeEndTask = nil
        // Release is the semantic end of a held interaction. The observer may
        // emit `dropped` before `grabbing=false`, or omit `dropped` for short
        // holds, so both raw facts converge here.
        context.mascot.transaction { transaction in
            transaction.clearBehavior(key: "grab-shake")
            transaction.clearBehavior(key: "grab")
            _ = transaction.behavior(
                .rest,
                priority: Self.dropReleasePriority,
                mode: .exclusive,
                routingPolicy: MascotRoutingPolicy(delivery: .responsive, entry: .followPath),
                ttl: Self.dropReleaseTTL,
                key: "drop-release"
            )
        }
    }

    private func startHapticRepeat(_ haptics: HapticsContext) {
        guard hapticRepeatTask == nil else { return }
        hapticRepeatTask = makeHapticRepeatTask(hapticRepeatInterval, haptics)
    }

    private func stopHapticRepeat() {
        hapticRepeatTask?.cancel()
        hapticRepeatTask = nil
    }
}
