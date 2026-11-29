import AppKit
import SwiftUI

/// Passive notification with optional icon and call-to-action link.
/// One step up from `PlainRenderer` — for notifications that want a
/// visual anchor (app icon, status symbol) and a clickable destination.
///
/// Draws on the Canson toast panel (dark context): white title, muted-white
/// body, Daidai icon and CTA. The CTA deepens to Shu with an underline on hover.
struct CardRenderer: View {
    let payload: CardPayload

    @State private var isCTAHovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if let iconName = payload.iconSystemName, !iconName.isEmpty {
                Image(systemName: iconName)
                    .font(MaskoType.body)
                    .foregroundStyle(CansonCeremony.accent)
                    .frame(width: 18, alignment: .center)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(payload.title)
                    .font(MaskoType.label)
                    .tracking(-0.2)
                    .foregroundStyle(CansonCeremony.textPrimary)
                    .lineLimit(2)
                if let body = payload.body, !body.isEmpty {
                    Text(body)
                        .font(MaskoType.caption)
                        .lineSpacing(4) // ~1.5 line height at 12pt
                        .foregroundStyle(CansonCeremony.textMuted)
                        .lineLimit(4)
                }
                if let cta = payload.ctaLabel, let url = payload.ctaUrl {
                    Button(action: { NSWorkspace.shared.open(url) }) {
                        Text(cta)
                            .font(MaskoType.label)
                            .foregroundStyle(isCTAHovering ? Constants.orangeHover : CansonCeremony.accent)
                            .underline(isCTAHovering)
                    }
                    .buttonStyle(.plain)
                    .onHover { isCTAHovering = $0 }
                    .padding(.top, 2)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: 300, alignment: .leading)
    }
}
