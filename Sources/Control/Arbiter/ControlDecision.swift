import Foundation

struct ControlDecision: Equatable {
    var notificationToast: AgentLifecycleToast?
    var mascotRequestedInputs: [MascotRequestedInput]

    init(
        notificationToast: AgentLifecycleToast? = nil,
        mascotRequestedInputs: [MascotRequestedInput] = []
    ) {
        self.notificationToast = notificationToast
        self.mascotRequestedInputs = mascotRequestedInputs
    }
}
