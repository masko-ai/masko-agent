import Foundation
@testable import masko

/// Records what a session of bus activity tells the desk mascot. Lets tests
/// assert on the mascot's pose timeline without rendering any SwiftUI.
///
/// The recorder wires itself into an ``E2EHarness``: every resolved mascot
/// input goes into a real ``MascotPlayerRuntime`` whose player is a
/// ``FakeMascotPlayer``, and the timeline reads back the behavior values the
/// player was given. Routed agent events and `EventBus.onInteraction`
/// callbacks still add timeline markers.
///
/// The player owns graph routing, so this recorder does not route a graph.
/// It names the pose the fixture canvas settles in for the values the player
/// holds (see ``pose(attention:working:)``), which is what the Mac is
/// responsible for: telling the player the right values at the right time.
@MainActor
final class MascotTimeline {

    struct Entry: CustomStringConvertible {
        let marker: String
        let nodeId: String
        let inputs: [String: Bool]

        var description: String {
            "[\(marker)] @ \(nodeId) \(inputs.sorted { $0.key < $1.key })"
        }
    }

    private let harness: E2EHarness
    private let runtime: MascotPlayerRuntime
    private let player = FakeMascotPlayer()
    private var inputSubscription: MascotInputSubscription?
    private var pendingResolvedFrames: [String: PendingResolvedFrame] = [:]
    private(set) var entries: [Entry] = []

    private struct PendingResolvedFrame {
        var updates: [MascotOverlayInputUpdate] = []
        var inputsByName: [String: MascotInput] = [:]
        var evaluationInputName: String?

        var isComplete: Bool {
            let expectedBehaviorNames = Set(
                MascotBehaviorFamily.allCases.map(\.inputName)
                + MascotCanvasInput.Behavior.metadataInputNames
            )
            guard expectedBehaviorNames.isSubset(of: Set(inputsByName.keys)) else {
                return false
            }
            guard let evaluationInputName else {
                return true
            }
            if evaluationInputName.hasPrefix(MascotCanvasInput.Action.prefix) {
                return inputsByName[evaluationInputName] != nil
            }
            return true
        }
    }

    init(harness: E2EHarness, canvasFixture: String) throws {
        self.harness = harness
        let canvasURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(canvasFixture)")
        let data = try Data(contentsOf: canvasURL)
        let config = MascotConfigUpgrader.upgrade(
            try JSONDecoder().decode(MaskoAnimationConfig.self, from: data)
        )
        var document = MascotDeliveryDocument.wrapping(config)
        document.applyMacUpgrades()
        let cache = VideoCache(
            cacheDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("mascot-timeline-\(UUID().uuidString)"),
            downloader: TimelineNoDownloads(),
            validateVideo: { _ in true }
        )
        let prepared = MascotPlayableDelivery(
            config: config,
            document: document,
            source: nil,
            mascotKey: "config:\(config.name)"
        ).prepared(cache: cache)
        let player = self.player
        runtime = MascotPlayerRuntime(
            prepared: prepared,
            presenter: nil,
            bus: nil,
            cache: cache,
            makePlayer: { _, _ in player }
        )

        // Callbacks are invoked on the main actor by EventBus (which is
        // @MainActor-isolated), so record synchronously: a Task hop would
        // defer the snapshot past the caller's next assertion.
        harness.onAgentEvent = { [weak self] event in
            self?.mark("publish:\(event.hookEventName)")
        }
        harness.bus.onInteraction = { [weak self] interaction in
            self?.mark("interact:\(interaction.request.toolName ?? "request")")
        }
        inputSubscription = harness.bus.subscribe(stage: .resolved, name: nil) { [weak self] input in
            guard let self else { return }
            guard let value = input.value else { return }
            self.applyResolvedInput(input, value: value)
        }

        // Anchor the timeline at the starting pose.
        mark("start")
    }

    /// Snapshot what the player holds now under the supplied marker.
    func mark(_ marker: String) {
        let values = heldValues
        entries.append(Entry(
            marker: marker,
            nodeId: Self.pose(
                attention: values["behavior::attention"] ?? false,
                working: values["behavior::working"] ?? false
            ),
            inputs: values
        ))
    }

    /// The ordered list of distinct poses the mascot visited, collapsing
    /// consecutive duplicates. This is what most tests want to assert on.
    var pathSimplified: [String] {
        var out: [String] = []
        for entry in entries {
            if out.last != entry.nodeId { out.append(entry.nodeId) }
        }
        return out
    }

    /// The pose the mascot settles in for what the player holds now.
    var currentNodeId: String {
        let values = heldValues
        return Self.pose(
            attention: values["behavior::attention"] ?? false,
            working: values["behavior::working"] ?? false
        )
    }

    /// The pose the Otto fixture canvas settles in for these values: its
    /// `alert` edges need `behavior::attention`, its `watching` edges need
    /// `behavior::working` without attention, and everything else returns
    /// to `idle`.
    static func pose(attention: Bool, working: Bool) -> String {
        if attention { return "alert" }
        if working { return "watching" }
        return "idle"
    }

    // MARK: - Private

    /// The last boolean the runtime set on the player for each name.
    private var heldValues: [String: Bool] {
        var values: [String: Bool] = [:]
        for call in player.calls {
            let parts = call.split(separator: " ")
            guard parts.count >= 3, parts[0] == "set" else { continue }
            switch parts[2] {
            case "true": values[String(parts[1])] = true
            case "false": values[String(parts[1])] = false
            default: continue
            }
        }
        return values
    }

    private func applyResolvedInput(_ input: MascotInput, value: ConditionValue) {
        guard let frameId = input.metadata[MascotResolvedFrameMetadata.id] else {
            runtime.setResolvedInput(
                name: input.name,
                value: value,
                loopExitMode: .afterLoop,
                routingPolicy: nil,
                payload: nil,
                options: MascotOverlayInputOptions()
            )
            mark("input:\(input.name)")
            return
        }

        var frame = pendingResolvedFrames[frameId] ?? PendingResolvedFrame()
        frame.updates.append(MascotOverlayInputUpdate(name: input.name, value: value))
        frame.inputsByName[input.name] = input
        if let evaluationInputName = input.metadata[MascotResolvedFrameMetadata.evaluationInput] {
            frame.evaluationInputName = evaluationInputName
        }

        guard frame.isComplete else {
            pendingResolvedFrames[frameId] = frame
            return
        }

        pendingResolvedFrames.removeValue(forKey: frameId)
        let evaluationInputName = frame.evaluationInputName ?? input.name
        runtime.setResolvedInputs(
            frame.updates,
            evaluationInputName: evaluationInputName,
            loopExitMode: .afterLoop,
            routingPolicy: nil,
            payload: nil,
            options: MascotOverlayInputOptions()
        )
        mark("frame:\(evaluationInputName)")
    }
}

private struct TimelineNoDownloads: VideoDownloading {
    func download(
        from url: URL,
        to stagingURL: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> VideoDownloadResponse {
        throw URLError(.notConnectedToInternet)
    }
}
