import Foundation

@MainActor
protocol MascotResolvedInputSink: AnyObject {
    func publishResolvedInputs(_ frame: MascotResolvedInputFrame)
}

/// Publishes resolved behavior/action `MascotInput` envelopes.
/// Raw external input ingestion and canvas delivery stay outside this channel.
@MainActor
final class MascotInputChannel: MascotResolvedInputSink {
    private let publish: (MascotInput) -> Void
    private let supportsInput: (String) -> Bool
    private let onUnsupportedPerformance: (MascotRequestedInput) -> Void
    /// Actions published `true` by the last frame, with their request
    /// metadata, so each one is published `false` when it leaves the set.
    private var lastPublishedActionMetadata: [String: [String: String]] = [:]
    private var lastMissingObservationKey: String?
    private var resolvedFrameSequence = 0

    init(
        publish: @escaping (MascotInput) -> Void,
        supportsInput: @escaping (String) -> Bool = { _ in true },
        onUnsupportedPerformance: @escaping (MascotRequestedInput) -> Void = { _ in }
    ) {
        self.publish = publish
        self.supportsInput = supportsInput
        self.onUnsupportedPerformance = onUnsupportedPerformance
    }

    func supportsAction(named action: String) -> Bool {
        supportsInput(MascotCanvasInput.Action.inputName(for: action))
    }

    func publishResolvedInputs(_ frame: MascotResolvedInputFrame) {
        // Arbitration answers only which requested intent won. Capability
        // projection happens here, after that verdict: when the winner's
        // animation is missing, the best supported request plays instead,
        // ranked by the same rule. A missing animation therefore never blanks
        // the mascot to rest while another request could play, and never
        // alters ranking, suppression, or request lifetime.
        let deliveredFrame = projectForDelivery(frame)
        let isFallback = deliveredFrame.winner != nil && deliveredFrame.winner?.id != frame.winner?.id
        let winnerName = deliveredFrame.evaluationInputName
        // The canvas origin names the request that actually plays.
        let frameMetadata = resolvedFrameMetadata(
            resolvedWinner: isFallback ? deliveredFrame.winner : frame.winner,
            deliveredWinner: deliveredFrame.winner,
            winnerName: winnerName
        )
        // Only a performance that did not play as asked is reported.
        let deliveryOutcome = deliveredFrame.winner == nil
            ? "unsupported"
            : (isFallback ? "fallback" : "delivered")
        if deliveryOutcome != "delivered",
           let resolvedWinner = frame.winner,
           let resolutionId = frameMetadata[MascotResolvedFrameMetadata.id] {
            AnalyticsService.shared.recordMascotPerformanceResolved(
                resolutionId: resolutionId,
                request: resolvedWinner,
                requestedInput: resolvedWinner.name,
                deliveredInput: frameMetadata[MascotResolvedFrameMetadata.deliveredInput],
                deliveryOutcome: deliveryOutcome
            )
        }
        publishBehaviorInputs(deliveredFrame.behaviorSnapshot, frameMetadata: frameMetadata)

        // Every action the delivered app holds is on; actions that left the
        // set turn off with the metadata they were published with.
        var publishedActionMetadata: [String: [String: String]] = [:]
        for request in deliveredGroup(deliveredFrame) where request.actionName != nil {
            guard publishedActionMetadata[request.name] == nil else { continue }
            let requestMetadata = request.inputMetadata
            publishedActionMetadata[request.name] = requestMetadata
            publishResolved(
                name: request.name,
                value: .bool(true),
                metadata: requestMetadata.merging(frameMetadata) { _, new in new }
            )
        }
        for name in lastPublishedActionMetadata.keys.sorted()
        where publishedActionMetadata[name] == nil {
            let metadata = (lastPublishedActionMetadata[name] ?? [:]).merging(frameMetadata) { _, new in new }
            publishResolved(name: name, value: .bool(false), metadata: metadata)
        }
        lastPublishedActionMetadata = publishedActionMetadata
    }

    /// The delivered app's requests this mascot can play, winner first.
    private func deliveredGroup(_ frame: MascotResolvedInputFrame) -> [MascotRequestedInput] {
        frame.deliveredRequests.filter { supportsInput($0.name) }
    }

    private func projectForDelivery(
        _ frame: MascotResolvedInputFrame
    ) -> MascotResolvedInputFrame {
        guard let winner = frame.winner else {
            lastMissingObservationKey = nil
            return frame
        }

        // Performance: one support lookup per winner, and one per other
        // active request only when the winner is missing. No timers, I/O, or
        // retained cache.
        guard !supportsInput(winner.name) else {
            lastMissingObservationKey = nil
            return frame
        }
        observeMissing(winner, inputName: winner.name)
        // The next supported request plays, for example the agent's working
        // pose under a reminder that asks for an animation this mascot lacks.
        // Rest plays only when nothing else can.
        let fallback = MascotRequestRanking.winner(in: frame.activeRequestedInputs.filter {
            $0.id != winner.id && supportsInput($0.name)
        })
        // The fallback's app is delivered whole, like any winner's.
        let group = MascotResolvedInputFrame.deliveredRequests(
            winner: fallback,
            in: frame.activeRequestedInputs
        ).filter { $0.id != winner.id && supportsInput($0.name) }
        return frame.delivering(
            winner: fallback,
            behaviorSnapshot: MascotBehaviorResolver.resolve(
                requestedInputs: MascotResolvedInputFrame.groupBehavior(in: group).map { [$0] } ?? []
            )
        )
    }

    private func observeMissing(
        _ request: MascotRequestedInput,
        inputName: String
    ) {
        let key = "\(request.id):\(inputName)"
        guard lastMissingObservationKey != key else { return }
        lastMissingObservationKey = key
        onUnsupportedPerformance(request)
    }

    func publishBehaviorInputs(_ decision: MascotResolvedBehaviorInputs) {
        publishBehaviorInputs(
            decision,
            frameMetadata: resolvedFrameMetadata(winnerName: decision.winner?.family.inputName)
        )
    }

    private func publishBehaviorInputs(
        _ decision: MascotResolvedBehaviorInputs,
        frameMetadata: [String: String]
    ) {
        let winnerName = decision.winner?.family.inputName
        let winnerMetadata = behaviorMetadata(for: decision.winner)
        for family in MascotBehaviorFamily.allCases {
            let name = family.inputName
            guard supportsInput(name), let value = decision.inputs[name] else {
                continue
            }
            let metadata = name == winnerName
                ? winnerMetadata.merging(frameMetadata) { _, new in new }
                : frameMetadata
            publishResolved(
                name: name,
                value: value,
                metadata: metadata
            )
        }
        for name in MascotCanvasInput.Behavior.metadataInputNames {
            if let value = decision.inputs[name] {
                publishResolved(name: name, value: value, metadata: frameMetadata)
            }
        }
    }

    private func publishResolved(name: String, value: ConditionValue) {
        publishResolved(name: name, value: value, metadata: [:])
    }

    private func publishResolved(name: String, value: ConditionValue, metadata: [String: String]) {
        publish(MascotInput(
            stage: .resolved,
            name: name,
            value: value,
            source: "mascot-arbiter",
            appId: metadata[MascotResolvedFrameMetadata.appId],
            metadata: metadata
        ))
    }

    private func behaviorMetadata(for winner: MascotRequestedBehaviorInput?) -> [String: String] {
        guard let winner else { return [:] }
        var metadata = ["loopExitMode": winner.loopExitMode.rawValue]
        metadata.merge(winner.routingPolicy.metadata) { current, _ in current }
        metadata["inputLifetime"] = winner.inputLifetime.rawValue
        if let speed = winner.payload?.motion?.speed, speed.isFinite {
            metadata["motion.speed"] = String(speed)
        }
        return metadata
    }

    private func resolvedFrameMetadata(
        resolvedWinner: MascotRequestedInput?,
        deliveredWinner: MascotRequestedInput?,
        winnerName: String?
    ) -> [String: String] {
        var metadata = resolvedFrameMetadata(winnerName: winnerName)
        if let resolvedWinner {
            metadata[MascotResolvedFrameMetadata.requestId] = resolvedWinner.id
            metadata[MascotResolvedFrameMetadata.inputSource] = resolvedWinner.source
            metadata[MascotResolvedFrameMetadata.requestedInput] = resolvedWinner.name
        }
        if let winnerName, deliveredWinner != nil {
            metadata[MascotResolvedFrameMetadata.deliveredInput] = winnerName
        }
        if let appId = resolvedWinner?.appId {
            metadata[MascotResolvedFrameMetadata.appId] = appId
        }
        if let frameId = metadata[MascotResolvedFrameMetadata.id] {
            metadata[MascotResolvedFrameMetadata.resolutionId] = frameId
        }
        return metadata
    }

    private func resolvedFrameMetadata(winnerName: String?) -> [String: String] {
        resolvedFrameSequence += 1
        var metadata = [
            MascotResolvedFrameMetadata.id: UUID().uuidString,
            MascotResolvedFrameMetadata.sequence: String(resolvedFrameSequence),
            MascotResolvedFrameMetadata.evaluationInput: winnerName ?? MascotBehaviorFamily.rest.inputName
        ]
        if let winnerName {
            metadata[MascotResolvedFrameMetadata.winner] = winnerName
        }
        return metadata
    }

}
