import Foundation

@MainActor
final class AppRuntimeMascotControl {
    private let publish: (MascotInput) -> Void
    private let placeMascot: (MascotPlacementPreference, Bool) -> Void
    private let speechSurface: MascotSpeechSurface
    private let inputArbiter: MascotInputArbiter
    private let supportsInput: (String) -> Bool

    var activeRequests: [MascotRequestedInput] {
        inputArbiter.activeRequestedInputs
    }

    var resolvedWinner: MascotRequestedInput? {
        inputArbiter.resolvedWinner
    }

    init(
        publish: @escaping (MascotInput) -> Void,
        placeMascot: @escaping (MascotPlacementPreference, Bool) -> Void,
        speechSurface: MascotSpeechSurface = MascotSpeechSurface(),
        supportsInput: @escaping (String) -> Bool,
        onUnsupportedPerformance: @escaping (MascotRequestedInput) -> Void = { _ in },
        isReactionPending: @escaping (String) -> Bool = { _ in false },
        expiryScheduler: @escaping MascotInputArbiter.ExpiryScheduler = MascotInputArbiter.defaultExpiryScheduler
    ) {
        self.publish = publish
        self.placeMascot = placeMascot
        self.speechSurface = speechSurface
        self.supportsInput = supportsInput
        let deliveryChannel = MascotInputChannel(
            publish: publish,
            supportsInput: supportsInput,
            onUnsupportedPerformance: onUnsupportedPerformance
        )
        self.inputArbiter = MascotInputArbiter(
            resolvedInputSink: deliveryChannel,
            expiryScheduler: expiryScheduler
        )
        inputArbiter.isReactionPending = isReactionPending
    }

    /// The mascot finished the reactions these one-off requests asked for.
    func reactionFinished(requestIds: Set<String>) {
        inputArbiter.reactionFinished(requestIds: requestIds)
    }

    func context(
        for appId: String,
        currentMascot: @escaping () -> MascotRuntimeSnapshot? = { nil }
    ) -> MascotContext {
        // One builder for every mascot request. The target (family vs named)
        // is the only axis of variation; arbitration, TTL, dedupe, and
        // lifetime are shared.
        let requestInput: (
            _ target: MascotInputTarget,
            _ priority: Double,
            _ mode: MascotInputMode,
            _ routingPolicy: MascotRoutingPolicy,
            _ inputLifetime: MascotInputLifetime,
            _ payload: MascotBehaviorPayload?,
            _ ttl: TimeInterval?,
            _ dedupeKey: String?
        ) -> String = { [inputArbiter, publish] target, priority, mode, routingPolicy, inputLifetime, payload, ttl, dedupeKey in
            let id = UUID().uuidString
            let request = MascotRequestedInput(
                id: id,
                source: appId,
                appId: appId,
                target: target,
                mode: mode,
                routingPolicy: routingPolicy,
                priority: priority,
                payload: payload?.withMotionClampedToRequestRange(),
                expiresAt: ttl.map { Date().addingTimeInterval($0) },
                dedupeKey: dedupeKey,
                inputLifetime: inputLifetime
            )
            publish(MascotInput(
                stage: .requested,
                name: request.name,
                source: appId,
                appId: appId,
                metadata: request.inputMetadata
            ))
            inputArbiter.upsert(request)
            return id
        }

        return MascotContext(
            current: currentMascot,
            place: { [placeMascot, publish] preference, animated in
                // The id only names this request in the inspector timeline.
                let id = UUID().uuidString
                publish(MascotInput(
                    stage: .requested,
                    name: "mascot.placement",
                    source: appId,
                    appId: appId,
                    metadata: [
                        "id": id,
                        "preference": preference.rawValue,
                        "animated": String(animated)
                    ]
                ))
                placeMascot(preference, animated)
                return id
            },
            behavior: { family, priority, mode, routingPolicy, inputLifetime, payload, ttl, dedupeKey in
                requestInput(.behavior(family), priority, mode, routingPolicy, inputLifetime, payload, ttl, dedupeKey)
            },
            action: { name, priority, routingPolicy, inputLifetime, mode, ttl, dedupeKey in
                requestInput(.action(name), priority, mode, routingPolicy, inputLifetime, nil, ttl, dedupeKey)
            },
            speech: { [speechSurface, inputArbiter, publish] text, priority, mode, ttl, typing, linkedBehavior, dedupeKey in
                let request = MascotSpeechRequest(
                    source: appId,
                    text: text,
                    priority: priority,
                    mode: mode,
                    ttl: ttl,
                    typing: typing,
                    linkedBehavior: linkedBehavior,
                    dedupeKey: dedupeKey
                )
                publish(MascotInput(
                    stage: .requested,
                    name: "mascot.speech",
                    source: appId,
                    appId: appId,
                    metadata: [
                        "id": request.id,
                        "priority": String(priority),
                        "mode": mode.rawValue,
                        "typing": String(typing),
                        "linkedBehavior": linkedBehavior?.rawValue ?? ""
                    ]
                ))
                if let linkedBehavior {
                    let routingPolicy: MascotRoutingPolicy = linkedBehavior == .error
                        ? MascotRoutingPolicy(delivery: .reflex, entry: .startTargetLoop)
                        : .settledPath
                    let behaviorRequest = MascotRequestedInput(
                        id: "\(request.id)-speech-behavior",
                        source: appId,
                        appId: appId,
                        target: .behavior(linkedBehavior),
                        mode: .interrupt,
                        routingPolicy: routingPolicy,
                        priority: priority,
                        payload: nil,
                        expiresAt: ttl.map { Date().addingTimeInterval($0) },
                        dedupeKey: "speech:\(request.id)"
                    )
                    publish(MascotInput(
                        stage: .requested,
                        name: behaviorRequest.name,
                        source: appId,
                        appId: appId,
                        metadata: behaviorRequest.inputMetadata
                    ))
                    inputArbiter.upsert(behaviorRequest)
                }
                return speechSurface.submit(request)
            },
            clear: { [inputArbiter] inputId in
                inputArbiter.clear(id: inputId)
            },
            clearSpeech: { [speechSurface] speechId in
                speechSurface.clear(id: speechId)
            },
            transaction: { [inputArbiter, publish] build in
                var transaction = MascotInputTransaction(source: appId)
                build(&transaction)
                for request in transaction.requestedInputs {
                    publish(MascotInput(
                        stage: .requested,
                        name: request.name,
                        source: appId,
                        appId: appId,
                        metadata: request.inputMetadata
                    ))
                }
                inputArbiter.apply(transaction)
            },
            clearBehaviorByKey: { [inputArbiter] key, scope in
                inputArbiter.clear(source: appId, dedupeKey: scope.dedupeKey(for: key))
            },
            clearSpeechByKey: { [speechSurface] key, scope in
                speechSurface.clear(source: appId, dedupeKey: scope.dedupeKey(for: key))
            },
            supportsInput: { [self] name in
                self.supportsInput(name)
            }
        )
    }

    func clear(source: String) {
        inputArbiter.clear(source: source)
        speechSurface.clear(source: source)
    }

    func reset() {
        inputArbiter.reset()
        speechSurface.reset()
    }

    /// Drop mascot-specific actions and re-project portable held behaviors
    /// against the newly committed graph.
    func runtimeMascotDidCommit() {
        inputArbiter.runtimeMascotDidCommit()
    }
}
