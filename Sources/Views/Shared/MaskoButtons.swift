import SwiftUI

// MARK: - Button kit
//
// The cards around the mascot use one primary role:
//   ChunkyOrangeButtonStyle: primary CTA (Daidai fill, Sumi label)
//
// Two fixed chunky variants only — `.standard` (radius 4) for compact CTAs
// in dense chrome, `.hero` (radius 12) for primary hero CTAs. No
// per-call-site radius or padding overrides: if a button doesn't fit either
// variant, the surrounding layout is wrong, not the button.

/// Fixed size/geometry variants for chunky buttons.
enum ChunkyButtonVariant {
    /// Compact CTA in dense chrome: radius 4, 16/8 padding.
    case standard
    /// Primary hero CTA: radius 12, 22/12 padding.
    case hero

    var cornerRadius: CGFloat {
        switch self {
        case .standard: Constants.cornerRadiusSmall
        case .hero: Constants.cornerRadiusHeroButton
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .standard: 16
        case .hero: 22
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .standard: 8
        case .hero: 12
        }
    }
}

// MARK: - Chunky orange button (primary CTA)

/// Primary CTA matching the web kit: Daidai fill with a **Sumi** label
/// (dark text on orange is the brand rule — 6.6:1; never white at rest),
/// a flat #b74308 offset shadow (4pt, no blur) that shortens to 1pt on
/// press while the button translates down 2pt, and a hover state that
/// deepens the fill to Shu and flips the label to white — hover deepens,
/// never lightens.
///
/// The press beat is the kit's signature motion (80ms). Disabled drops the
/// shadow entirely and mutes the fill — deliberately flat, clearly
/// non-interactive.
///
/// Apply to primary CTAs only.
struct ChunkyOrangeButtonStyle: ButtonStyle {
    var variant: ChunkyButtonVariant = .hero
    /// For full-width CTAs whose label manages its own width.
    var fillsWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        ChunkyBody(
            configuration: configuration,
            variant: variant,
            fillsWidth: fillsWidth,
            fill: Constants.orangePrimary,
            hoverFill: Constants.orangeHover,
            shadow: Constants.orangeShadow,
            label: Constants.textPrimary,
            hoverLabel: .white
        )
    }
}

// MARK: - Shared chunky body

private struct ChunkyBody: View {
    let configuration: ButtonStyle.Configuration
    let variant: ChunkyButtonVariant
    let fillsWidth: Bool
    let fill: Color
    let hoverFill: Color
    let shadow: Color
    let label: Color
    let hoverLabel: Color

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(MaskoType.label)
            .foregroundColor(labelColor)
            .padding(.horizontal, fillsWidth ? 0 : variant.horizontalPadding)
            .padding(.vertical, variant.verticalPadding)
            .background(
                ZStack {
                    if isEnabled {
                        RoundedRectangle(cornerRadius: variant.cornerRadius, style: .continuous)
                            .fill(shadow)
                            .offset(y: configuration.isPressed ? 1 : 4)
                    }
                    RoundedRectangle(cornerRadius: variant.cornerRadius, style: .continuous)
                        .fill(fillColor)
                }
            )
            .offset(y: isEnabled && configuration.isPressed ? 2 : 0)
            .animation(Motion.standard(Motion.fast), value: configuration.isPressed)
            .animation(Motion.standard(Motion.fast), value: isHovered)
            .onHover { isHovered = $0 && isEnabled }
    }

    private var fillColor: Color {
        guard isEnabled else { return fill.opacity(0.42) }
        return isHovered ? hoverFill : fill
    }

    private var labelColor: Color {
        guard isEnabled else { return label.opacity(0.55) }
        return isHovered ? hoverLabel : label
    }
}
