import Foundation

struct MascotRuntimeEventTrigger {
    let name: String
}

struct MascotOverlayInputUpdate {
    let name: String
    let value: ConditionValue
    /// This input's own lifetime when the frame carries several requests, so
    /// a one-off next to a held input is still used up by the clip it plays.
    var lifetime: MascotInputLifetime? = nil
    /// The request that turned this input on, when the frame says. The
    /// player's runtime ends it when its reaction is done.
    var requestId: String? = nil
}

/// Domain identity of the app request currently driving mascot execution.
/// This is carried with resolved input so routing and playback remain
/// attributable without passing developer-timeline objects through runtime APIs.
struct MascotInputOrigin: Equatable, Sendable {
    let requestId: String
    let appId: String?
    let inputSource: String?
    let resolutionId: String?
    let requestedInput: String?
    let deliveredInput: String?

    init(
        requestId: String,
        appId: String?,
        inputSource: String? = nil,
        resolutionId: String? = nil,
        requestedInput: String? = nil,
        deliveredInput: String? = nil
    ) {
        self.requestId = requestId
        self.appId = appId
        self.inputSource = inputSource
        self.resolutionId = resolutionId
        self.requestedInput = requestedInput
        self.deliveredInput = deliveredInput
    }
}

struct MascotOverlayInputOptions {
    var inputLifetime: MascotInputLifetime? = nil
    var origin: MascotInputOrigin? = nil
}

/// Main-actor boundary from the control/runtime layers into mascot execution.
///
/// Control may request input refreshes and capability checks; the
/// concrete overlay still owns panels and state-machine execution.
@MainActor
protocol MascotOverlayRuntimeSurface: AnyObject {
    func handleEventTrigger(_ trigger: MascotRuntimeEventTrigger)
    func setMascotInput(
        name: String,
        value: ConditionValue,
        loopExitMode: MascotBehaviorLoopExitMode,
        routingPolicy: MascotRoutingPolicy?,
        payload: MascotBehaviorPayload?,
        options: MascotOverlayInputOptions
    )
    func setMascotInputs(
        _ updates: [MascotOverlayInputUpdate],
        evaluationInputName: String,
        loopExitMode: MascotBehaviorLoopExitMode,
        routingPolicy: MascotRoutingPolicy?,
        payload: MascotBehaviorPayload?,
        options: MascotOverlayInputOptions
    )
    func refreshMascotInputSnapshot()
    func supportsMascotInput(_ name: String) -> Bool
    /// Whether the mascot still has to play the reaction a one-off request
    /// asked for. The arbiter keeps such a request alive past its time.
    func isMascotReactionPending(requestId: String) -> Bool
}

extension MascotOverlayRuntimeSurface {
    func isMascotReactionPending(requestId: String) -> Bool { false }
}

extension MascotOverlayRuntimeSurface {
    func setMascotInput(
        name: String,
        value: ConditionValue,
        loopExitMode: MascotBehaviorLoopExitMode,
        routingPolicy: MascotRoutingPolicy?,
        payload: MascotBehaviorPayload?
    ) {
        setMascotInput(
            name: name,
            value: value,
            loopExitMode: loopExitMode,
            routingPolicy: routingPolicy,
            payload: payload,
            options: MascotOverlayInputOptions()
        )
    }

    func setMascotInputs(
        _ updates: [MascotOverlayInputUpdate],
        evaluationInputName: String,
        loopExitMode: MascotBehaviorLoopExitMode,
        routingPolicy: MascotRoutingPolicy?,
        payload: MascotBehaviorPayload?,
        options: MascotOverlayInputOptions = MascotOverlayInputOptions()
    ) {
        for update in updates {
            setMascotInput(
                name: update.name,
                value: update.value,
                loopExitMode: update.name == evaluationInputName ? loopExitMode : .afterLoop,
                routingPolicy: update.name == evaluationInputName ? routingPolicy : nil,
                payload: update.name == evaluationInputName ? payload : nil,
                options: update.name == evaluationInputName ? options : MascotOverlayInputOptions()
            )
        }
    }
}

/// Main-actor boundary for app-originated mascot placement.
///
/// Placement requests are semantic preferences. The concrete overlay resolves
/// them against the current screen and delegates movement to physics.
@MainActor
protocol MascotOverlayPlacementSurface: AnyObject {
    func placeMascot(_ preference: MascotPlacementPreference, animated: Bool)
}
