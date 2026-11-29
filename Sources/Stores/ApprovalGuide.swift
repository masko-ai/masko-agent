import AppKit

/// When an agent session waits for the person's approval, the mascot asks
/// whether to go there ("Claude Code needs your OK in ‹title›. Go there?").
/// On yes it opens that conversation and walks over to point at it. It never
/// answers the approval: that stays on the approval card.
///
/// Performance: one look at the waiting approvals a second; nothing else
/// until one appears.
@MainActor
final class ApprovalGuide {
    static let defaultsKey = "approvalGuideEnabled"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }

    private weak var store: AppStore?
    private let host: MaskoMCPAppHost
    private var seen: Set<UUID> = []
    private var timer: Timer?
    private var isGuiding = false

    init(store: AppStore, host: MaskoMCPAppHost) {
        self.store = store
        self.host = host
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard Self.isEnabled, !isGuiding, let store else { return }
        let approvals = store.controlInteractionSurface.activeApprovals
        seen.formIntersection(approvals.map(\.id))
        guard let next = approvals.first(where: { !seen.contains($0.id) && $0.sessionId != nil }) else { return }
        seen.insert(next.id)
        guard let session = store.sessionStore.sessions.first(where: { $0.id == next.sessionId }) else { return }
        // Hermes is answered on its own card, and often runs on another
        // computer, so there is nowhere to go: no second card for it.
        guard session.agentSource != .hermes else { return }
        isGuiding = true
        Task { @MainActor in
            await guide(to: session)
            isGuiding = false
        }
    }

    private func guide(to session: AgentSession) async {
        let agent = AgentConnectionTarget(source: session.agentSource)?.displayName ?? "An agent"
        let title = session.title ?? session.projectName ?? "a session"
        let answer = await host.ask(
            question: "\(agent) needs your OK in “\(title)”. Go there?",
            options: ["Go there", "Later"], timeout: 60, askedBy: agent
        )
        guard case .answered("Go there") = answer else { return }
        IDETerminalFocus.focusSession(session)
        // The conversation takes a moment to come to the front.
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        guard let target = Self.target(for: session) else { return }
        let animations = host.moves()?.animations ?? []
        if let point = ["pointRight", "pointLeft"].first(where: animations.contains) ?? animations.first(where: { $0.lowercased().contains("point") }) {
            _ = await host.performMascot(point, at: target, part: nil, moment: nil, seconds: 5)
        } else {
            _ = await host.moveMascot(to: target)
        }
    }

    /// Where the session is on screen: its row in the Claude app's sidebar,
    /// found by its title. Nil when it is not visible.
    static func target(for session: AgentSession) -> CGPoint? {
        guard session.hostSessionId != nil, let title = session.title, !title.isEmpty else { return nil }
        guard case let .success(found) = ScreenElementFinder.find(String(title.prefix(28)), in: "Claude") else { return nil }
        return found.first?.center
    }
}
