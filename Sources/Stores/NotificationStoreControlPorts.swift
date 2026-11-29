import Foundation

@MainActor
struct NotificationStoreControlPorts {
    let responseResolver: InteractionResolutionChannel
    let interactionLifecycle: InteractionLifecycleChannel
    let interactionChannel: InteractionChannel
    let notificationChannel: NotificationChannel
    let lifecycleEvents: ControlInteractionLifecycleEvents
}
