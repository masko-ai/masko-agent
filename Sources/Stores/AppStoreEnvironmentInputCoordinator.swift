import Foundation

@MainActor
protocol EnvironmentInputMonitoring: AnyObject {
    var onInputChanged: ((String, ConditionValue) -> Void)? { get set }
    func start()
    func stop()
}

extension EnvironmentMonitor: EnvironmentInputMonitoring {}

@MainActor
protocol MascotInputBus: AnyObject {
    func publish(_ input: MascotInput)

    @discardableResult
    func subscribe(
        stage: MascotInputStage?,
        name: String?,
        onInput: @escaping (MascotInput) -> Void
    ) -> MascotInputSubscription

    func unsubscribe(_ subscription: MascotInputSubscription)
}

extension EventBus: MascotInputBus {}

@MainActor
final class AppStoreEnvironmentInputCoordinator {
    private struct PendingResolvedFrame {
        var updates: [MascotOverlayInputUpdate] = []
        var canvasInputs: [MascotInput] = []
        var evaluationInputName: String?
        var sequence: Int?
        var routingPolicy: MascotRoutingPolicy?
        var payload: MascotBehaviorPayload?
        var options: MascotOverlayInputOptions?
        var flushScheduled = false
    }

    private struct LatestResolvedInputValue {
        let sequence: Int
        let value: ConditionValue
    }

    private let environmentMonitor: any EnvironmentInputMonitoring
    private let bus: any MascotInputBus
    private let overlayRuntimeSurface: () -> (any MascotOverlayRuntimeSurface)?
    private var overlayInputSubscription: MascotInputSubscription?
    private var pendingResolvedFrames: [String: PendingResolvedFrame] = [:]
    private var latestSeenResolvedFrameSequence: Int?
    private var latestSeenResolvedValueByName: [String: LatestResolvedInputValue] = [:]

    init(
        environmentMonitor: any EnvironmentInputMonitoring,
        bus: any MascotInputBus,
        overlayRuntimeSurface: @escaping () -> (any MascotOverlayRuntimeSurface)?
    ) {
        self.environmentMonitor = environmentMonitor
        self.bus = bus
        self.overlayRuntimeSurface = overlayRuntimeSurface
    }

    func install() {
        guard overlayInputSubscription == nil else { return }

        overlayInputSubscription = bus.subscribe(stage: .resolved, name: nil) { [weak self] input in
            guard let value = input.value else { return }
            if self?.bufferResolvedFrameInput(input, value: value) == true {
                return
            }
            self?.deliverResolvedInput(input, value: value)
        }

        environmentMonitor.onInputChanged = { [weak self] name, value in
            self?.bus.publish(MascotInput(
                stage: .raw,
                name: name,
                value: value,
                source: "environment"
            ))
        }
    }

    func start() {
        environmentMonitor.start()
    }

    func stop() {
        environmentMonitor.stop()
        environmentMonitor.onInputChanged = nil

        if let overlayInputSubscription {
            bus.unsubscribe(overlayInputSubscription)
            self.overlayInputSubscription = nil
        }
        pendingResolvedFrames.removeAll()
        latestSeenResolvedFrameSequence = nil
        latestSeenResolvedValueByName.removeAll()
    }

    private func bufferResolvedFrameInput(_ input: MascotInput, value: ConditionValue) -> Bool {
        guard let frameId = input.metadata[MascotResolvedFrameMetadata.id] else {
            return false
        }

        var frame = pendingResolvedFrames[frameId] ?? PendingResolvedFrame()
        frame.updates.append(MascotOverlayInputUpdate(
            name: input.name,
            value: value,
            lifetime: inputLifetime(from: input.metadata),
            requestId: input.metadata["id"]
                ?? (input.metadata[MascotResolvedFrameMetadata.winner] == input.name
                    ? input.metadata[MascotResolvedFrameMetadata.requestId]
                    : nil)
        ))
        frame.canvasInputs.append(input)

        let evaluationInputName = input.metadata[MascotResolvedFrameMetadata.evaluationInput]
        if let evaluationInputName {
            frame.evaluationInputName = evaluationInputName
        }
        if let sequence = resolvedFrameSequence(from: input.metadata) {
            frame.sequence = sequence
            if latestSeenResolvedFrameSequence.map({ sequence > $0 }) ?? true {
                latestSeenResolvedFrameSequence = sequence
            }
            if latestSeenResolvedValueByName[input.name].map({ sequence >= $0.sequence }) ?? true {
                latestSeenResolvedValueByName[input.name] = LatestResolvedInputValue(sequence: sequence, value: value)
            }
        }
        if input.name == evaluationInputName || input.metadata[MascotResolvedFrameMetadata.winner] == input.name {
            frame.routingPolicy = routingPolicy(from: input.metadata)
            frame.payload = MascotBehaviorPayload(metadata: input.metadata)
            frame.options = MascotOverlayInputOptions(
                inputLifetime: inputLifetime(from: input.metadata),
                origin: inputOrigin(from: input.metadata)
            )
        }

        if !frame.flushScheduled {
            frame.flushScheduled = true
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.flushResolvedFrame(id: frameId)
            }
        }

        pendingResolvedFrames[frameId] = frame
        return true
    }

    private func flushResolvedFrame(id: String) {
        guard let frame = pendingResolvedFrames.removeValue(forKey: id),
              let evaluationInputName = frame.evaluationInputName ?? frame.updates.last?.name else {
            return
        }
        if let sequence = frame.sequence,
           let latestSeenResolvedFrameSequence,
           sequence < latestSeenResolvedFrameSequence {
            deliverStaleClears(frame)
            return
        }

        let routingPolicy = frame.routingPolicy ?? MascotRoutingPolicy.settledPath
        // The arbiter publishes one resolved frame per decision. Applying the
        // whole frame prevents old behavior/action truth values from routing
        // before their paired clears or winners reach the graph.
        overlayRuntimeSurface()?.setMascotInputs(
            frame.updates,
            evaluationInputName: evaluationInputName,
            loopExitMode: routingPolicy.loopExitMode,
            routingPolicy: routingPolicy,
            payload: frame.payload,
            options: frame.options ?? MascotOverlayInputOptions()
        )
        for input in frame.canvasInputs {
            deliverCanvasProof(input)
        }
    }

    private func deliverResolvedInput(_ input: MascotInput, value: ConditionValue) {
        let routingPolicy = routingPolicy(from: input.metadata)
        let payload = MascotBehaviorPayload(metadata: input.metadata)
        overlayRuntimeSurface()?.setMascotInput(
            name: input.name,
            value: value,
            loopExitMode: routingPolicy.loopExitMode,
            routingPolicy: routingPolicy,
            payload: payload,
            options: MascotOverlayInputOptions(
                inputLifetime: inputLifetime(from: input.metadata),
                origin: inputOrigin(from: input.metadata)
            )
        )
        deliverCanvasProof(input)
    }

    private func deliverStaleClears(_ frame: PendingResolvedFrame) {
        let clearUpdates = frame.updates.filter { update in
            guard case .bool(false) = update.value else { return false }
            guard update.name.hasPrefix(MascotCanvasInput.Action.prefix) else { return false }
            guard let sequence = frame.sequence,
                  let latest = latestSeenResolvedValueByName[update.name],
                  latest.sequence == sequence,
                  case .bool(false) = latest.value else {
                return false
            }
            return true
        }
        guard !clearUpdates.isEmpty else { return }

        let routingPolicy = MascotRoutingPolicy.settledPath
        overlayRuntimeSurface()?.setMascotInputs(
            clearUpdates,
            evaluationInputName: clearUpdates.last?.name ?? frame.evaluationInputName ?? MascotBehaviorFamily.rest.inputName,
            loopExitMode: routingPolicy.loopExitMode,
            routingPolicy: routingPolicy,
            payload: nil,
            options: MascotOverlayInputOptions()
        )
        let clearNames = Set(clearUpdates.map(\.name))
        for input in frame.canvasInputs where clearNames.contains(input.name) {
            deliverCanvasProof(input)
        }
    }

    private func deliverCanvasProof(_ input: MascotInput) {
        bus.publish(MascotInput(
            stage: .canvas,
            name: input.name,
            value: input.value,
            source: "overlay",
            appId: input.appId,
            metadata: input.metadata
        ))
    }

    private func routingPolicy(from metadata: [String: String]) -> MascotRoutingPolicy {
        let loopExitMode = MascotBehaviorLoopExitMode(rawValue: metadata["loopExitMode"] ?? "") ?? .afterLoop
        return MascotRoutingPolicy(metadata: metadata) ?? MascotRoutingPolicy(loopExitMode: loopExitMode)
    }

    private func inputLifetime(from metadata: [String: String]) -> MascotInputLifetime? {
        metadata["inputLifetime"].flatMap(MascotInputLifetime.init(rawValue:))
    }

    private func inputOrigin(from metadata: [String: String]) -> MascotInputOrigin? {
        guard let requestId = metadata[MascotResolvedFrameMetadata.requestId] else {
            return nil
        }
        return MascotInputOrigin(
            requestId: requestId,
            appId: metadata[MascotResolvedFrameMetadata.appId],
            inputSource: metadata[MascotResolvedFrameMetadata.inputSource],
            resolutionId: metadata[MascotResolvedFrameMetadata.resolutionId],
            requestedInput: metadata[MascotResolvedFrameMetadata.requestedInput],
            deliveredInput: metadata[MascotResolvedFrameMetadata.deliveredInput]
        )
    }

    private func resolvedFrameSequence(from metadata: [String: String]) -> Int? {
        metadata[MascotResolvedFrameMetadata.sequence].flatMap(Int.init)
    }
}

private extension MascotBehaviorPayload {
    init?(metadata: [String: String]) {
        guard let rawSpeed = metadata["motion.speed"],
              let speed = Double(rawSpeed),
              speed.isFinite else {
            return nil
        }
        self.init(motion: MascotBehaviorMotion(speed: speed))
    }
}
