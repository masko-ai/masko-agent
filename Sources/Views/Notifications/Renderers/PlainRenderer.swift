import SwiftUI

/// Passive title + body notification. The simplest shape — any source can use it.
/// No actions, no icon, no CTA. For richer passive shapes use `CardRenderer`.
///
/// Draws on the Canson toast panel (dark context): white title, muted-white body.
struct PlainRenderer: View {
    let payload: PlainPayload

    var body: some View {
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
        }
        .padding(8)
        .frame(maxWidth: 280, alignment: .leading)
    }
}
