import Foundation

struct MascotSpeechRequest: Equatable {
    let id: String
    let source: String
    let text: String
    let priority: Double
    let mode: MascotInputMode
    let expiresAt: Date?
    let typing: Bool
    let linkedBehavior: MascotBehaviorFamily?
    let dedupeKey: String?
    let lifecycleIdentity: MaskoSurfaceLifecycleIdentity?

    init(
        id: String = UUID().uuidString,
        source: String,
        text: String,
        priority: Double,
        mode: MascotInputMode,
        ttl: TimeInterval?,
        typing: Bool,
        linkedBehavior: MascotBehaviorFamily?,
        dedupeKey: String?,
        lifecycleIdentity: MaskoSurfaceLifecycleIdentity? = nil
    ) {
        self.id = id
        self.source = source
        self.text = text
        self.priority = priority
        self.mode = mode
        self.expiresAt = ttl.map { Date().addingTimeInterval($0) }
        self.typing = typing
        self.linkedBehavior = linkedBehavior
        self.dedupeKey = dedupeKey
        self.lifecycleIdentity = lifecycleIdentity
    }
}

struct MascotSpeechDisplay: Equatable, Identifiable {
    let id: String
    let source: String
    let text: String
    let priority: Double
    let mode: MascotInputMode
    let typing: Bool
    let linkedBehavior: MascotBehaviorFamily?
    let lifecycleIdentity: MaskoSurfaceLifecycleIdentity?
}

@Observable
final class MascotSpeechSurface {
    static let surfaceDefinition = MaskoSurfaceDefinition(
        id: "host.speech",
        archetype: .notice
    )
    var onStateChanged: (() -> Void)?
    private(set) var current: MascotSpeechDisplay?
    private var requestsById: [String: MascotSpeechRequest] = [:]
    private var expirationTask: Task<Void, Never>?
    private let selectionTracker = MaskoSurfaceProjectionSelectionTracker()

    @discardableResult
    func submit(_ request: MascotSpeechRequest) -> String {
        if let dedupeKey = request.dedupeKey,
           let existing = requestsById.first(where: {
               $0.value.source == request.source && $0.value.dedupeKey == dedupeKey
           }) {
            requestsById.removeValue(forKey: existing.key)
        }
        requestsById[request.id] = request
        resolve()
        return request.id
    }

    func clear(id: String) {
        requestsById.removeValue(forKey: id)
        resolve()
    }

    func clear(source: String, dedupeKey: String? = nil) {
        requestsById = requestsById.filter { _, request in
            if request.source != source { return true }
            if let dedupeKey { return request.dedupeKey != dedupeKey }
            return false
        }
        resolve()
    }

    func reset() {
        expirationTask?.cancel()
        expirationTask = nil
        requestsById.removeAll()
        current = nil
        recordSelection(winner: nil)
        onStateChanged?()
    }

    private func resolve(now: Date = Date()) {
        requestsById = requestsById.filter { _, request in
            guard let expiresAt = request.expiresAt else { return true }
            return expiresAt > now
        }

        let winner = requestsById.values.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.id < rhs.id
        }.first
        recordSelection(winner: winner)

        let next = winner.map {
            MascotSpeechDisplay(
                id: $0.id,
                source: $0.source,
                text: $0.text,
                priority: $0.priority,
                mode: $0.mode,
                typing: $0.typing,
                linkedBehavior: $0.linkedBehavior,
                lifecycleIdentity: $0.lifecycleIdentity
            )
        }
        if next != current {
            current = next
            onStateChanged?()
        }
        scheduleExpiration(for: winner)
    }

    private func recordSelection(winner: MascotSpeechRequest?) {
        selectionTracker.record(
            candidates: requestsById.values.compactMap(\.lifecycleIdentity),
            selectedPresentationIds: Set([winner?.lifecycleIdentity?.presentationId].compactMap { $0 }),
            source: "host-speech-selector",
            rendererSurfaceId: Self.surfaceDefinition.id
        )
    }

    private func scheduleExpiration(for request: MascotSpeechRequest?) {
        expirationTask?.cancel()
        expirationTask = nil
        guard let expiresAt = request?.expiresAt else { return }
        let delay = max(0, expiresAt.timeIntervalSinceNow)
        expirationTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            resolve()
        }
    }

    var surfaceParticipation: MaskoSurfaceParticipation? {
        current.map { display in
            MaskoSurfaceParticipation(
                definition: Self.surfaceDefinition,
                attention: MaskoSurfaceAttention(
                    mode: display.mode.surfaceMode,
                    priority: display.priority
                ),
                lifecycleIdentity: display.lifecycleIdentity
            )
        }
    }
}

extension MascotInputMode {
    /// Speech shares the request vocabulary, and the surface arbiter reads
    /// the same three modes under its own type.
    var surfaceMode: MaskoAppSurfaceAttentionMode {
        switch self {
        case .background: return .background
        case .exclusive: return .exclusive
        case .interrupt: return .interrupt
        }
    }
}
