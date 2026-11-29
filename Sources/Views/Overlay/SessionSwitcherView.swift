import SwiftUI

/// Compact session switcher overlay positioned near the mascot.
/// Triggered by double-tap Cmd when 2+ sessions are active.
///
/// Canson ceremony card like every overlay: #0b0b0b panel, white ink,
/// hairline border, no shadow. Selection is the Daidai edge bar + a quiet
/// white well - never a Daidai tint (orange washes mix to brown on
/// Canson).
struct SessionSwitcherView: View {
    let surfaceDecisionStore: MaskoSurfaceDecisionStore
    @Environment(SessionSwitcherStore.self) var store
    @Environment(GlobalHotkeyManager.self) var hotkeyManager

    var body: some View {
        if store.isActive,
           surfaceDecisionStore.isVisible(SessionSwitcherStore.surfaceDefinition.id) {
            VStack(alignment: .leading, spacing: 0) {
                if store.sessions.isEmpty {
                    Text("No active sessions")
                        .font(MaskoType.metadata)
                        .foregroundStyle(CansonCeremony.textMuted)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                } else {
                    ForEach(Array(store.sessions.enumerated()), id: \.element.id) { index, session in
                        SessionSwitcherRow(
                            session: session,
                            index: index,
                            digitPrefix: hotkeyManager.digitModifierPrefix,
                            isSelected: index == store.selectedIndex,
                            showShortcuts: hotkeyManager.isCmdHeld,
                            onTap: { store.tapConfirm(index: index) }
                        )

                        if index < store.sessions.count - 1 {
                            Rectangle()
                                .fill(CansonCeremony.border)
                                .frame(height: 1)
                                .padding(.leading, 12)
                        }
                    }
                }

                // Hint bar — always visible
                Rectangle()
                    .fill(CansonCeremony.border)
                    .frame(height: 1)
                Text("\(hotkeyManager.doubleTapModifierLabel)\(hotkeyManager.doubleTapModifierLabel) switch · \(hotkeyManager.confirmLabel) focus · esc cancel")
                    .font(MaskoType.metadata)
                    .foregroundStyle(CansonCeremony.textMuted)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            .animation(Motion.standard(Motion.fast), value: hotkeyManager.isCmdHeld)
            .cansonCard()
        }
    }
}

private struct SessionSwitcherRow: View {
    let session: SessionSwitcherStore.Item
    let index: Int
    let digitPrefix: String
    let isSelected: Bool
    let showShortcuts: Bool
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // Daidai left accent for selected row
            RoundedRectangle(cornerRadius: 1.5)
                .fill(isSelected ? Constants.orangePrimary : Color.clear)
                .frame(width: 3, height: 28)

            // Phase status dot
            Circle()
                .fill(phaseColor)
                .frame(width: 7, height: 7)

            // Project name + phase
            VStack(alignment: .leading, spacing: 1) {
                Text(projectLabel)
                    .font(MaskoType.metadata)
                    .foregroundStyle(CansonCeremony.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    if let account = session.accountLabel {
                        Circle()
                            .fill(accountColor)
                            .frame(width: 5, height: 5)
                        Text(account)
                            .foregroundStyle(accountColor)
                        Text("·")
                    }
                    Text(phaseLabel)
                    if let ago = relativeTime {
                        Text("·")
                        Text(ago)
                    }
                }
                .font(MaskoType.metadata)
                .foregroundStyle(CansonCeremony.textMuted)
            }

            Spacer()

            // Shortcut badge — only when Cmd is held
            if showShortcuts {
                ActionBadge(label: "\(digitPrefix)\(index + 1)")
                    .padding(.trailing, 4)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
        .background(isSelected ? Color.white.opacity(0.08) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
    }

    private var projectLabel: String {
        session.projectLabel
    }

    private var accountColor: Color {
        ClaudeAccountRegistry.color(named: session.accountColorName ?? "")
    }

    private var phaseColor: Color {
        switch session.phase {
        case .running: return Constants.successGreen
        case .idle: return Color.white.opacity(0.35)
        case .compacting: return Constants.warningYellow
        }
    }

    private var phaseLabel: String {
        switch session.phase {
        case .running: return "Running"
        case .idle: return "Idle"
        case .compacting: return "Compacting"
        }
    }

    private var relativeTime: String? {
        guard let date = session.lastEventAt else { return nil }
        let seconds = Int(Date().timeIntervalSince(date))
        if seconds < 5 { return "now" }
        if seconds < 60 { return "\(seconds)s ago" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        return "\(hours)h ago"
    }
}
