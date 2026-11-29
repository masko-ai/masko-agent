import Foundation

/// Publishes what the playing mascot does (a pose entered, an animation
/// started or ended) as raw inputs, for app subscribers. Both engines use it.
@MainActor
enum MascotPlaybackEvents {
    static func publishNodeEntered(
        nodeId: String,
        nodeName: String,
        isLooping: Bool,
        bus: (any MascotInputBus)?
    ) {
        guard let bus else { return }
        // Playback inputs are event notifications for app subscribers. Pulse
        // them so they cannot become durable graph state by accident.
        let metadata = [
            "nodeId": nodeId,
            "nodeName": nodeName,
            "nodeNameKey": MascotRawInput.Mascot.normalizedNodeName(nodeName),
            "isLooping": String(isLooping)
        ]
        for name in [
            MascotRawInput.Mascot.nodeEntered(nodeId),
            MascotRawInput.Mascot.nodeEnteredName(nodeName)
        ] {
            publishRawEvent(name, metadata: metadata, bus: bus)
        }
        bus.publish(MascotInput(
            stage: .raw,
            name: MascotRawInput.Mascot.nodeEnteredLooping,
            value: .bool(isLooping),
            source: "overlay",
            metadata: metadata
        ))
    }

    static func publishEdgeStarted(
        edge: MaskoAnimationEdge,
        videoURL: URL,
        isLooping: Bool,
        config: MaskoAnimationConfig,
        bus: (any MascotInputBus)?
    ) {
        guard let bus else { return }
        var metadata = edgeMetadata(edge: edge, config: config)
        metadata["isLooping"] = String(isLooping)
        metadata["videoUrl"] = videoURL.absoluteString
        publishRawEvent(MascotRawInput.Mascot.edgeStarted(edge.id), metadata: metadata, bus: bus)
    }

    static func publishEdgeEnded(
        edge: MaskoAnimationEdge,
        timedOut: Bool,
        config: MaskoAnimationConfig,
        bus: (any MascotInputBus)?
    ) {
        guard let bus else { return }
        var metadata = edgeMetadata(edge: edge, config: config)
        metadata["timedOut"] = String(timedOut)
        publishRawEvent(MascotRawInput.Mascot.edgeEnded(edge.id), metadata: metadata, bus: bus)
        guard timedOut else { return }
        publishRawEvent(MascotRawInput.Mascot.edgeTimedOut(edge.id), metadata: metadata, bus: bus)
    }

    private static func publishRawEvent(
        _ name: String,
        metadata: [String: String],
        bus: any MascotInputBus
    ) {
        for value in [ConditionValue.bool(true), .bool(false)] {
            bus.publish(MascotInput(
                stage: .raw,
                name: name,
                value: value,
                source: "overlay",
                metadata: metadata
            ))
        }
    }

    private static func edgeMetadata(edge: MaskoAnimationEdge, config: MaskoAnimationConfig) -> [String: String] {
        [
            "edgeId": edge.id,
            "sourceNodeId": edge.source,
            "sourceNodeName": nodeName(edge.source, config: config),
            "targetNodeId": edge.target,
            "targetNodeName": nodeName(edge.target, config: config)
        ]
    }

    private static func nodeName(_ nodeId: String, config: MaskoAnimationConfig) -> String {
        config.nodes.first(where: { $0.id == nodeId })?.name ?? nodeId
    }
}
