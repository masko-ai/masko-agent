import Foundation

enum VideoPreparationProgress: Equatable, Sendable {
    /// The runtime is checking whether the requested media is already local.
    /// Keep the currently playing animation visible during this phase so a
    /// cache hit never flashes a loading state.
    case checkingCache
    case queued
    case downloading(receivedBytes: Int64, expectedBytes: Int64?)
    case validating
    case preparingPlayback
    case ready(cacheHit: Bool)
    case failed

    var isActive: Bool {
        switch self {
        case .checkingCache, .queued, .downloading, .validating, .preparingPlayback:
            return true
        case .ready, .failed:
            return false
        }
    }

    /// Whether the requested graph media is known to require preparation and
    /// should replace the previous animation with the centered loading card.
    var shouldReplaceCurrentMedia: Bool {
        switch self {
        case .queued, .downloading, .validating, .preparingPlayback:
            return true
        case .checkingCache, .ready, .failed:
            return false
        }
    }

    var fractionCompleted: Double? {
        guard case let .downloading(receivedBytes, expectedBytes) = self,
              let expectedBytes,
              expectedBytes > 0 else {
            return nil
        }
        return min(1, max(0, Double(receivedBytes) / Double(expectedBytes)))
    }

    var timelineStage: String {
        switch self {
        case .checkingCache:
            return "checking_cache"
        case .queued:
            return "queued"
        case .downloading:
            return "downloading"
        case .validating:
            return "validating"
        case .preparingPlayback:
            return "preparing_playback"
        case .ready(let cacheHit):
            return cacheHit ? "ready_cache_hit" : "ready_downloaded"
        case .failed:
            return "failed"
        }
    }
}

struct MascotMediaPreparationRequest: Equatable, Sendable {
    enum Purpose: String, Equatable, Sendable {
        case playback
        case cacheWarmup = "cache_warmup"
    }

    enum Kind: String, Equatable, Sendable {
        case loop
        case transition
    }

    let id: String
    let remoteURL: URL
    let cacheKey: String
    let mascotName: String
    let purpose: Purpose
    let kind: Kind
    let edgeId: String
    let animationName: String
    let sourceNodeId: String
    let sourceNodeName: String
    let targetNodeId: String
    let targetNodeName: String
    let appId: String?
    let requestId: String?

    init(
        id: String = UUID().uuidString,
        remoteURL: URL,
        mascotName: String,
        purpose: Purpose = .playback,
        kind: Kind,
        edgeId: String,
        animationName: String,
        sourceNodeId: String,
        sourceNodeName: String,
        targetNodeId: String,
        targetNodeName: String,
        appId: String? = nil,
        requestId: String? = nil
    ) {
        self.id = id
        self.remoteURL = remoteURL
        self.cacheKey = VideoCache.cacheKey(for: remoteURL)
        self.mascotName = mascotName
        self.purpose = purpose
        self.kind = kind
        self.edgeId = edgeId
        self.animationName = animationName
        self.sourceNodeId = sourceNodeId
        self.sourceNodeName = sourceNodeName
        self.targetNodeId = targetNodeId
        self.targetNodeName = targetNodeName
        self.appId = appId
        self.requestId = requestId
    }

    init(
        id: String = UUID().uuidString,
        remoteURL: URL,
        config: MaskoAnimationConfig,
        edge: MaskoAnimationEdge,
        purpose: Purpose = .playback,
        appId: String? = nil,
        requestId: String? = nil
    ) {
        let sourceName = config.nodes.first(where: { $0.id == edge.source })?.name ?? edge.source
        let targetName = config.nodes.first(where: { $0.id == edge.target })?.name ?? edge.target
        self.init(
            id: id,
            remoteURL: remoteURL,
            mascotName: config.name,
            purpose: purpose,
            kind: edge.isLoop ? .loop : .transition,
            edgeId: edge.id,
            animationName: edge.isLoop
                ? "\(targetName) loop"
                : "\(sourceName) to \(targetName)",
            sourceNodeId: edge.source,
            sourceNodeName: sourceName,
            targetNodeId: edge.target,
            targetNodeName: targetName,
            appId: appId,
            requestId: requestId
        )
    }
}

enum MascotMediaPreparationTimeline {
    static func requested(_ request: MascotMediaPreparationRequest) {
        MaskoDeveloperTimeline.shared.emit(
            .mediaPreparationEvent,
            source: "mascot-media-preparation",
            context: MaskoTimelineContext(
                traceId: request.id,
                operationId: request.id
            ),
            level: .detail,
            appId: request.appId,
            requestId: request.requestId,
            playbackId: request.id,
            from: request.sourceNodeId,
            to: request.targetNodeId,
            details: [
                "stage": .string("requested"),
                "preparation_id": .string(request.id),
                "cache_key": .string(request.cacheKey),
                "mascot_name": .string(request.mascotName),
                "purpose": .string(request.purpose.rawValue),
                "media_kind": .string(request.kind.rawValue),
                "edge_id": .string(request.edgeId),
                "animation_name": .string(request.animationName),
                "source_node_id": .string(request.sourceNodeId),
                "source_node": .string(request.sourceNodeName),
                "target_node_id": .string(request.targetNodeId),
                "target_node": .string(request.targetNodeName)
            ]
        )

        #if DEBUG
        print(
            "[masko-agent] media preparation requested" +
                " preparation_id=\(request.id)" +
                " purpose=\(request.purpose.rawValue)" +
                " animation=\(request.animationName)" +
                " edge=\(request.edgeId)" +
                " cache_key=\(request.cacheKey)"
        )
        #endif
    }
}

struct MascotMediaLoaderLogContext: Equatable, Sendable {
    enum Source: String, Equatable, Sendable {
        case activationShell = "activation_shell"
        case runtimeActivation = "runtime_activation"
        case graphMedia = "graph_media"
    }

    let source: Source
    let activationId: UUID?
    let preparationId: String?
    let cacheKey: String?
    let animationName: String?
    let mascotName: String
    let progress: VideoPreparationProgress?
    let nodeId: String?
    let nodeName: String?
    let edgeId: String?
    let displayedEdgeId: String?
    let phase: String?
    let currentVideoFile: String?
    let appId: String?
    let requestId: String?

    init(
        source: Source,
        activationId: UUID? = nil,
        preparationId: String? = nil,
        cacheKey: String? = nil,
        animationName: String? = nil,
        mascotName: String,
        progress: VideoPreparationProgress?,
        nodeId: String? = nil,
        nodeName: String? = nil,
        edgeId: String? = nil,
        displayedEdgeId: String? = nil,
        phase: String? = nil,
        currentVideoFile: String? = nil,
        appId: String? = nil,
        requestId: String? = nil
    ) {
        self.source = source
        self.activationId = activationId
        self.preparationId = preparationId
        self.cacheKey = cacheKey
        self.animationName = animationName
        self.mascotName = mascotName
        self.progress = progress
        self.nodeId = nodeId
        self.nodeName = nodeName
        self.edgeId = edgeId
        self.displayedEdgeId = displayedEdgeId
        self.phase = phase
        self.currentVideoFile = currentVideoFile
        self.appId = appId
        self.requestId = requestId
    }

    func withProgress(_ progress: VideoPreparationProgress?) -> Self {
        Self(
            source: source,
            activationId: activationId,
            preparationId: preparationId,
            cacheKey: cacheKey,
            animationName: animationName,
            mascotName: mascotName,
            progress: progress,
            nodeId: nodeId,
            nodeName: nodeName,
            edgeId: edgeId,
            displayedEdgeId: displayedEdgeId,
            phase: phase,
            currentVideoFile: currentVideoFile,
            appId: appId,
            requestId: requestId
        )
    }
}

enum MascotMediaLoaderTimeline {
    static func visibilityChanged(
        visible: Bool,
        presentationId: String,
        context: MascotMediaLoaderLogContext,
        durationMilliseconds: Int? = nil
    ) {
        var details: [String: MaskoTimelineValue] = [
            "visible": .bool(visible),
            "presentation_id": .string(presentationId),
            "presentation_source": .string(context.source.rawValue),
            "activation_id": context.activationId.map { .string($0.uuidString) } ?? .null,
            "preparation_id": context.preparationId.map(MaskoTimelineValue.string) ?? .null,
            "cache_key": context.cacheKey.map(MaskoTimelineValue.string) ?? .null,
            "animation_name": context.animationName.map(MaskoTimelineValue.string) ?? .null,
            "mascot_name": .string(context.mascotName),
            "progress_stage": context.progress.map { .string($0.timelineStage) } ?? .null,
            "node_id": context.nodeId.map(MaskoTimelineValue.string) ?? .null,
            "node": context.nodeName.map(MaskoTimelineValue.string) ?? .null,
            "edge_id": context.edgeId.map(MaskoTimelineValue.string) ?? .null,
            "displayed_edge_id": context.displayedEdgeId.map(MaskoTimelineValue.string) ?? .null,
            "phase": context.phase.map(MaskoTimelineValue.string) ?? .null,
            "current_video_file": context.currentVideoFile.map(MaskoTimelineValue.string) ?? .null
        ]
        if let durationMilliseconds {
            details["visible_duration_ms"] = .int(durationMilliseconds)
        }

        let reason = visible ? "loader_presented" : "loader_dismissed"
        MaskoDeveloperTimeline.shared.emit(
            .mediaLoaderVisibilityChanged,
            source: "mascot-media-loader",
            level: .detail,
            reason: reason,
            appId: context.appId,
            requestId: context.requestId,
            durationMilliseconds: durationMilliseconds,
            details: details
        )

        #if DEBUG
        let state = visible ? "shown" : "hidden"
        let node = context.nodeName ?? context.nodeId ?? "none"
        let edge = context.edgeId ?? "none"
        let animation = context.animationName ?? "none"
        let stage = context.progress?.timelineStage ?? "none"
        let duration = durationMilliseconds.map { " duration_ms=\($0)" } ?? ""
        let activation = context.activationId.map { " activation_id=\($0.uuidString)" } ?? ""
        print(
            "[masko-agent] media loader \(state) source=\(context.source.rawValue)" +
                " node=\(node) animation=\(animation) edge=\(edge)" +
                " stage=\(stage)\(activation)\(duration)"
        )
        #endif
    }
}

struct PreparedVideo: Equatable, Sendable {
    let localURL: URL
    let durationSeconds: Double?
    let cacheHit: Bool
}

extension VideoDownloadPriority {
    var timelineName: String {
        switch self {
        case .foreground:
            return "foreground"
        case .background:
            return "background"
        }
    }
}

@MainActor
@Observable
final class VideoPreparationActivityCenter {
    static let shared = VideoPreparationActivityCenter()

    private(set) var activationId: UUID?
    private(set) var activationName: String?
    private(set) var activationKey: String?
    private(set) var activationProgress: VideoPreparationProgress?
    private(set) var activationRequiredDownload = false

    func shouldPresentActivationLoader(for activationId: UUID) -> Bool {
        self.activationId == activationId
            && activationName != nil
            && activationRequiredDownload
    }

    private init() {}

    func beginActivation(id: UUID, name: String, key: String?) {
        activationId = id
        activationName = name
        activationKey = key
        activationProgress = .checkingCache
        activationRequiredDownload = false
    }

    func reportActivation(
        id: UUID,
        key: String,
        progress: VideoPreparationProgress
    ) {
        guard activationId == id, activationKey == key else { return }
        activationProgress = progress
        switch progress {
        case .queued, .downloading, .validating, .preparingPlayback, .ready(cacheHit: false):
            activationRequiredDownload = true
        case .checkingCache, .ready(cacheHit: true), .failed:
            break
        }
    }

    func finishActivation(id: UUID? = nil) {
        if let id, activationId != id { return }
        activationId = nil
        activationName = nil
        activationKey = nil
        activationProgress = nil
        activationRequiredDownload = false
    }
}
