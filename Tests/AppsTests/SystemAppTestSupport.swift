import Foundation
@testable import masko

@MainActor
final class AppSpy {
    struct BehaviorRequest: Equatable {
        let family: MascotBehaviorFamily
        let priority: Double
        let mode: MascotInputMode
        let loopExitMode: MascotBehaviorLoopExitMode
        let routingPolicy: MascotRoutingPolicy
        let payload: MascotBehaviorPayload?
        let ttl: TimeInterval?
        let dedupeKey: String?
    }

    struct ActionRequest: Equatable {
        let name: String
        let priority: Double
        let mode: MascotInputLifetime
        let routingPolicy: MascotRoutingPolicy
        let ttl: TimeInterval?
        let dedupeKey: String?
    }

    var behaviorRequests: [BehaviorRequest] = []
    var clearedInputIds: [String] = []
    var clearedBehaviorKeys: [String] = []
    var actionRequests: [ActionRequest] = []
}

@MainActor
func makeContext(
    spy: AppSpy,
    appId: String = "test-app",
    supportsMascotInput: @escaping (String) -> Bool = { _ in false }
) -> AppRuntimeContext {
    return AppRuntimeContext(
        mascot: MascotContext(
            behavior: { family, priority, mode, routingPolicy, _, payload, ttl, dedupeKey in
                spy.behaviorRequests.append(AppSpy.BehaviorRequest(
                    family: family,
                    priority: priority,
                    mode: mode,
                    loopExitMode: routingPolicy.loopExitMode,
                    routingPolicy: routingPolicy,
                    payload: payload,
                    ttl: ttl,
                    dedupeKey: dedupeKey
                ))
                return UUID().uuidString
            },
            action: { name, priority, routingPolicy, inputLifetime, _, ttl, dedupeKey in
                spy.actionRequests.append(AppSpy.ActionRequest(
                    name: name,
                    priority: priority,
                    mode: inputLifetime,
                    routingPolicy: routingPolicy,
                    ttl: ttl,
                    dedupeKey: dedupeKey
                ))
                return UUID().uuidString
            },
            clear: { inputId in
                spy.clearedInputIds.append(inputId)
            },
            transaction: { build in
                var transaction = MascotInputTransaction(source: appId)
                build(&transaction)
                spy.clearedInputIds.append(contentsOf: transaction.clearIds)
                spy.clearedBehaviorKeys.append(contentsOf: transaction.clearSourceDedupeKeys.map(\.dedupeKey))
                for request in transaction.requestedInputs {
                    switch request.target {
                    case let .behavior(family):
                        spy.behaviorRequests.append(AppSpy.BehaviorRequest(
                            family: family,
                            priority: request.priority,
                            mode: request.mode,
                            loopExitMode: request.loopExitMode,
                            routingPolicy: request.routingPolicy,
                            payload: request.payload,
                            ttl: request.expiresAt.map { max(0, $0.timeIntervalSinceNow) },
                            dedupeKey: request.dedupeKey
                        ))
                    case let .action(name):
                        spy.actionRequests.append(AppSpy.ActionRequest(
                            name: name,
                            priority: request.priority,
                            mode: request.inputLifetime,
                            routingPolicy: request.routingPolicy,
                            ttl: request.expiresAt.map { max(0, $0.timeIntervalSinceNow) },
                            dedupeKey: request.dedupeKey
                        ))
                    }
                }
            },
            clearBehaviorByKey: { key, scope in
                spy.clearedBehaviorKeys.append(scope.dedupeKey(for: key))
            },
            supportsInput: supportsMascotInput
        ),
        interactions: .noop,
        haptics: .noop,
        agent: .noop
    )
}

/// An event bus over a sandboxed notification store and an empty session
/// store. The caller cleans up the sandbox.
@MainActor
func makeTestBus() -> (EventBus, TestSandbox) {
    let sandbox = TestSandbox()
    let notifications = NotificationStore(storageDirectory: sandbox.directory)
    let sessions = SessionStore()
    let bus = ControlSurfaceTestFactory.eventBus(notifications: notifications, sessions: sessions)
    return (bus, sandbox)
}

/// Keeps the newest value and metadata of every resolved input on a bus.
@MainActor
final class BusResolvedInputRecorder {
    private(set) var latest: [String: ConditionValue] = [:]
    private(set) var metadata: [String: [String: String]] = [:]

    init(_ bus: EventBus) {
        bus.subscribe(stage: .resolved, name: nil) { [self] input in
            guard let value = input.value else { return }
            latest[input.name] = value
            metadata[input.name] = input.metadata
        }
    }
}
