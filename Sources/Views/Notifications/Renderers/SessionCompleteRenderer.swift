import SwiftUI

/// Toast content for "task completed" events — the hero toast of the Canson
/// stack. A 28pt Daidai tile with a panel-ink checkmark, a "TASK COMPLETED"
/// eyebrow in Daidai, and the project name in white. The hosting shell adds the warm-glow shadow for this style
/// alone; every other toast keeps the quiet shadow.
struct SessionCompleteRenderer: View {
    let projectName: String
    var accountBadge: ClaudeAccountRegistry.Badge? = nil

    @Environment(GlobalHotkeyManager.self) private var hotkeyManager

    var body: some View {
        // Reveal the jump badge while the CARD-FOCUS modifier is held — the
        // badge advertises cardFocusLabel, so it must track that shortcut's
        // own modifier (independently rebindable from the Answer modifier).
        // This is the ONLY shortcut on the toast (wrapper dismiss badge off).
        let showShortcuts = hotkeyManager.isCardFocusModHeld
        return HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: MaskoRadius.surface)
                .fill(CansonCeremony.accent)
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(CansonCeremony.panel)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("TASK COMPLETED")
                    .font(MaskoType.metadata)
                    .tracking(Constants.eyebrowTracking(for: 11))
                    .foregroundStyle(CansonCeremony.accent)
                HStack(spacing: 6) {
                    Text(projectName)
                        .font(MaskoType.label)
                        .tracking(-0.2)
                        .foregroundStyle(CansonCeremony.textPrimary)
                        .lineLimit(1)
                    // Which Claude account finished - only with 2+ accounts.
                    if let accountBadge {
                        Circle()
                            .fill(ClaudeAccountRegistry.color(named: accountBadge.colorName))
                            .frame(width: 5, height: 5)
                        Text(accountBadge.label)
                            .font(MaskoType.metadata)
                            .foregroundStyle(CansonCeremony.textMuted)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 8)

            // Jump-to-agent hint in a single trailing slot: a terminal icon by
            // default, swapping to the ⌃M shortcut badge while ⌃ is held — so
            // it stays one balanced element, never two.
            Group {
                if showShortcuts {
                    ActionBadge(label: hotkeyManager.cardFocusLabel)
                } else {
                    Image(systemName: "terminal.fill")
                        .font(MaskoType.metadata)
                        .foregroundStyle(CansonCeremony.textMuted)
                }
            }
            .animation(Motion.standard(Motion.fast), value: showShortcuts)
        }
        .frame(maxWidth: 300, alignment: .leading)
    }
}
