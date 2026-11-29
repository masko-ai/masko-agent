import Foundation

/// Central event bus for the Masko desktop app.
///
/// A small routing class for mascot input fan-out and active interaction
/// continuations. Agent business effects are owned by system apps through
/// runtime contexts, not by the bus.
///
/// ```
/// connector → owning app → app runtime API → control surface → arbiter/channel
///
///                              interact (active, async)
///                                               │
///                                               ▼
///                              InteractionChannel + continuation
///                                               │
///                                               │ user clicks Allow / Deny / …
///                                               ▼
///                              InteractionResolutionChannel → onResolved
///                                               │
///                                               ▼
///                              bus resumes the continuation → caller unblocks
/// ```
///
/// The bus is `@MainActor`-isolated because every consumer (SwiftUI views,
/// the mascot player runtime, Control surfaces, stores) lives on the main actor.
@MainActor
final class EventBus {
    // MARK: - Backing stores and Control ports

    /// Live notification counts, read for the per-source unread raw inputs.
    let notificationCounts: () -> NotificationCounts
    let runtimeControlPorts: AppRuntimeControlPorts
    private let interactionCoordinator: ControlInteractionCoordinator

    // MARK: - App-level observers

    /// Called once per ``interact(_:)`` call, just before the active
    /// notification is added. Used for analytics tracking of active
    /// notifications (permission prompts, elicitation dialogs, questions).
    var onInteraction: ((InteractionSubmission) -> Void)?

    // MARK: - Mascot input broadcaster

    private struct InputHandler {
        let id: UUID
        let stage: MascotInputStage?
        let name: String?
        let onInput: (MascotInput) -> Void
    }

    private var inputHandlers: [InputHandler] = []

    /// Push a mascot input through the bus. All matching subscribers run
    /// synchronously on the main actor, in registration order. The bus does
    /// not interpret, transform, store, arbitrate, or render the input.
    ///
    /// Raw inputs are pre-arbiter facts. Requested inputs are app asks.
    /// Resolved inputs are canvas-safe arbiter choices. Canvas delivery is
    /// reported as a separate stage.
    func publish(_ input: MascotInput) {
        var details: [String: MaskoTimelineValue] = [
            "stage": .string(input.stage.rawValue),
            "name": .string(input.name)
        ]
        if let value = input.value {
            details["value"] = Self.timelineValue(value)
        }
        if let source = input.source {
            details["input_source"] = .string(source)
        }
        if !input.metadata.isEmpty {
            // Values are intentionally omitted here. Metadata is an extensible
            // transport bag and may contain paths, URLs, or app-owned payloads.
            // Domain owners emit the small typed facts needed for diagnosis.
            details["metadata_keys"] = .strings(input.metadata.keys.sorted())
        }
        MaskoDeveloperTimeline.shared.emit(
            .mascotInputPublished,
            source: "event-bus",
            level: input.stage == .requested ? .detail : .diagnostic,
            appId: input.appId ?? input.metadata[MascotResolvedFrameMetadata.appId],
            requestId: Self.requestId(for: input),
            timestamp: input.timestamp,
            details: details
        )

        for handler in inputHandlers {
            let stageMatches = handler.stage == nil || handler.stage == input.stage
            let nameMatches = handler.name == nil || handler.name == input.name
            if stageMatches && nameMatches {
                handler.onInput(input)
            }
        }
    }

    private static func timelineValue(_ value: ConditionValue) -> MaskoTimelineValue {
        switch value {
        case .bool(let value): return .bool(value)
        case .number(let value): return .double(value)
        }
    }

    private static func requestId(for input: MascotInput) -> String? {
        switch input.stage {
        case .requested:
            return input.metadata["id"]
        case .resolved, .canvas:
            return input.metadata[MascotResolvedFrameMetadata.requestId]
        case .raw:
            return nil
        }
    }

    /// Subscribe to mascot inputs. Pass nil filters to receive every input.
    @discardableResult
    func subscribe(
        stage: MascotInputStage? = nil,
        name: String? = nil,
        onInput: @escaping (MascotInput) -> Void
    ) -> MascotInputSubscription {
        let handler = InputHandler(id: UUID(), stage: stage, name: name, onInput: onInput)
        inputHandlers.append(handler)
        return MascotInputSubscription(id: handler.id, stage: stage, name: name)
    }

    /// Detach a previously-installed input subscriber.
    func unsubscribe(_ subscription: MascotInputSubscription) {
        inputHandlers.removeAll { $0.id == subscription.id }
    }

    // MARK: - Init

    init(
        notificationCounts: @escaping () -> NotificationCounts,
        runtimeControlPorts: AppRuntimeControlPorts,
        interactionCoordinator: ControlInteractionCoordinator
    ) {
        self.notificationCounts = notificationCounts
        self.runtimeControlPorts = runtimeControlPorts
        self.interactionCoordinator = interactionCoordinator
    }

    /// Resume any still-pending continuations. Connector lifecycle is owned
    /// by ``ConnectorRegistry``; this method only prevents awaiting tasks from
    /// leaking during teardown.
    func stopAll() {
        interactionCoordinator.resumeAll()
    }

    // MARK: - Interact (active notifications)

    /// Present an active notification to the user and suspend until
    /// they respond.
    ///
    /// The interaction's request + transport are handed to
    /// ``InteractionChannel/add(request:transport:)`` which performs dedup,
    /// PreToolUse correlation, and UI wiring. The continuation is keyed
    /// by `interaction.request.id` so the `onResolved` hook can match it
    /// when the user answers.
    ///
    /// Returns normally when the notification is resolved via any path
    /// (allow, deny, updated input, updated permissions, silent remove
    /// from transport close). Callers do not need to differentiate —
    /// the ``ResponseTransport`` already sent the reply before we
    /// resume. Tests assert on the transport's recorded calls.
    func interact(_ interaction: InteractionSubmission) async {
        onInteraction?(interaction)
        TrafficCapture.logBus(
            kind: "interact",
            event: summarize(interaction.request, sourceId: interaction.sourceId)
        )

        await interactionCoordinator.interact(
            request: interaction.request,
            transport: interaction.transport,
            responseHandler: interaction.responseHandler
        )
    }

    // MARK: - Private

    /// Compact, JSON-safe summary of an interaction. Skips tool bodies so a
    /// busy agent session does not blow up the log size; the raw body is
    /// already in the `in` record from LocalServer.
    private func summarize(_ request: InteractionRequest, sourceId: String? = nil) -> [String: Any] {
        var out: [String: Any] = ["id": request.id.uuidString]
        if let s = request.source { out["source"] = s }
        if let s = sourceId { out["source_id"] = s }
        if let sid = request.sessionId { out["session_id"] = sid }
        if let tool = request.toolName { out["tool_name"] = tool }
        if let tuid = request.toolUseId { out["tool_use_id"] = tuid }
        if let project = request.projectName { out["project"] = project }
        if let nt = request.notificationType { out["notification_type"] = nt }
        if let msg = request.message { out["message"] = msg }
        return out
    }
}
