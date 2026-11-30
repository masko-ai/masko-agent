import Foundation

@Observable
final class SessionSwitcherStore {
    static let surfaceDefinition = MaskoSurfaceDefinition(
        id: "host.session-switcher",
        archetype: .panel,
        keyboardPolicy: .modal,
        cardinality: .oneQueued,
        shortcutScope: .modal,
        shortcuts: [
            .next, .previous, .confirm, .exit, .select, .focus,
            .unmodifiedNavigation, .unmodifiedExit, .confirmOnDoubleTap,
            .configuredShortcuts
        ]
    )
    private static let attentionPriority: Double = 88
    struct Item: Identifiable, Equatable {
        let id: String
        let projectLabel: String
        let phase: AgentSession.Phase
        let startedAt: Date
        let lastEventAt: Date?
        /// Claude account badge - set only when 2+ accounts are configured,
        /// so single-account users see the row exactly as before.
        var accountLabel: String? = nil
        var accountColorName: String? = nil
    }

    private(set) var isActive = false
    private(set) var selectedIndex: Int = 0
    private(set) var sessions: [Item] = []
    private var autoDismissTimer: Timer?

    var surfaceParticipation: MaskoSurfaceParticipation? {
        guard isActive else { return nil }
        return MaskoSurfaceParticipation(
            definition: Self.surfaceDefinition,
            attention: MaskoSurfaceAttention(
                mode: .interrupt,
                priority: Self.attentionPriority
            )
        )
    }

    /// Called when user taps a row — AppStore wires this to focus terminal + dismiss.
    var onTapConfirm: ((String) -> Void)?
    /// Called when auto-dismiss fires so presentation and arbitration refresh.
    var onAutoDismiss: (() -> Void)?

    func open(sessions: [Item]) {
        // Running sessions first, then by most recently active.
        self.sessions = sorted(sessions)
        self.selectedIndex = 0 // Start on the most recent session
        self.isActive = true
        resetAutoDismissTimer()
    }

    func selectNext() {
        guard isActive, !sessions.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % sessions.count
        resetAutoDismissTimer()
    }

    func selectPrevious() {
        guard isActive, !sessions.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + sessions.count) % sessions.count
        resetAutoDismissTimer()
    }

    func selectIndex(_ index: Int) {
        guard isActive, index >= 0, index < sessions.count else { return }
        selectedIndex = index
    }

    var selectedSessionId: String? {
        guard isActive, selectedIndex >= 0, selectedIndex < sessions.count else { return nil }
        return sessions[selectedIndex].id
    }

    func confirm() -> String? {
        guard isActive else { return nil }
        let sessionId = selectedSessionId
        close()
        return sessionId
    }

    /// Select an index and immediately confirm (for tap/click interactions).
    func tapConfirm(index: Int) {
        guard isActive, index >= 0, index < sessions.count else { return }
        selectedIndex = index
        if let sessionId = confirm() {
            onTapConfirm?(sessionId)
        }
    }

    /// Refresh the session list while keeping the current selection if possible.
    func refresh(sessions: [Item]) {
        guard isActive else { return }
        let previousId = selectedSessionId
        self.sessions = sorted(sessions)
        if let previousId, let newIdx = self.sessions.firstIndex(where: { $0.id == previousId }) {
            selectedIndex = newIdx
        } else {
            selectedIndex = min(selectedIndex, max(sessions.count - 1, 0))
        }
    }

    private func sorted(_ sessions: [Item]) -> [Item] {
        sessions.sorted {
            if $0.phase == .running && $1.phase != .running { return true }
            if $0.phase != .running && $1.phase == .running { return false }
            return ($0.lastEventAt ?? $0.startedAt) > ($1.lastEventAt ?? $1.startedAt)
        }
    }

    func close() {
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        isActive = false
        sessions = []
        selectedIndex = 0
    }

    /// Auto-dismiss after 5 seconds of no interaction to prevent stuck keyboard capture.
    private func resetAutoDismissTimer() {
        autoDismissTimer?.invalidate()
        autoDismissTimer = Timer.scheduledTimer(withTimeInterval: IdleAutoDismiss.delay, repeats: false) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.isActive else { return }
                self.close()
                self.onAutoDismiss?()
            }
        }
    }
}
