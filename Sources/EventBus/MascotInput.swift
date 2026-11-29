import Foundation

/// One item moving through the mascot input pipeline.
///
/// The stage says where this input is in the pipeline: raw fact, requested
/// input, resolved input, or canvas delivery.
struct MascotInput {
    let timestamp: Date
    let stage: MascotInputStage
    let name: String
    let value: ConditionValue?
    let source: String?
    /// Set only when the request originated from a registered Masko app.
    /// `source` remains the broader routing/source vocabulary.
    let appId: String?
    let metadata: [String: String]

    init(
        timestamp: Date = Date(),
        stage: MascotInputStage,
        name: String,
        value: ConditionValue? = nil,
        source: String? = nil,
        appId: String? = nil,
        metadata: [String: String] = [:]
    ) {
        self.timestamp = timestamp
        self.stage = stage
        self.name = name
        self.value = value
        self.source = source
        self.appId = appId
        self.metadata = metadata
    }
}

enum MascotInputStage: String, Equatable, Sendable {
    /// Pre-arbiter facts such as `activity::typing` or `agent::promptSubmitted`.
    case raw
    /// App-requested input before arbitration, such as a requested behavior or action.
    case requested
    /// Arbiter-decided canvas-safe input such as `behavior::working`.
    case resolved
    /// Proof that an input was delivered to the state machine.
    case canvas
}

enum MascotResolvedFrameMetadata {
    static let id = "resolved.frame.id"
    static let sequence = "resolved.frame.sequence"
    static let evaluationInput = "resolved.frame.evaluation"
    static let winner = "resolved.frame.winner"
    static let requestId = "resolved.frame.request_id"
    static let appId = "resolved.frame.app_id"
    static let resolutionId = "performance.resolution_id"
    static let requestedInput = "performance.requested_input"
    static let deliveredInput = "performance.delivered_input"
    static let inputSource = "performance.input_source"
}
