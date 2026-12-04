import SwiftUI
import AppKit

// MARK: - Overlay style constants (Canson ceremony cards)
//
// Every overlay card is a dark Canson surface like the task-complete
// toast: #0b0b0b panel, white ink, Daidai accents, hairline white borders,
// and NO shadows (drop shadows composite as muddy halos on transparent
// overlay panels).

enum OverlayStyle {
    static let cardBg = CansonCeremony.panel
    static let cardBorder = CansonCeremony.border
    static let codeBg = Color.white.opacity(0.06)
    static let codeBorder = CansonCeremony.border
    static let codeText = Color.white.opacity(0.80)
    static let codeTextMuted = Color.white.opacity(0.55)
    static let textPrimary = Color.white
    static let textMuted = CansonCeremony.textMuted
    static let textHint = Color.white.opacity(0.45)
    static let orange = Constants.orangePrimary
    static let orangeBorder = Constants.orangePrimary.opacity(0.38)
    static let selectedBg = Color.white.opacity(0.06)
    static let selectedRing = Constants.orangePrimary
    static let denyBorder = Color.white.opacity(0.18)
    static let denyText = CansonCeremony.textMuted
    static let radioBorder = Color.white.opacity(0.32)
    static let inputBg = Color.white.opacity(0.08)
    static let wellBg = Color.white.opacity(0.08)

    static let tailHeight: CGFloat = 8
}

extension View {
    /// The shared Canson card chrome for overlay pieces: dark panel, rounded
    /// clip and hairline border. One modifier so every card stays identical.
    func cansonCard(radius: CGFloat = Constants.cornerRadius) -> some View {
        background(CansonCeremony.panel)
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .stroke(CansonCeremony.border, lineWidth: 1)
            )
    }
}

// MARK: - Dark ghost button (Deny/Skip on Canson cards)

/// Quiet secondary action on dark overlay cards: white-tinted well with a
/// hairline, white label. The light-kit SecondaryButtonStyle reads as a
/// glowing white slab here.
struct OverlayGhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MaskoType.label)
            .foregroundColor(OverlayStyle.textPrimary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.14 : 0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
            )
            .animation(Motion.standard(Motion.fast), value: configuration.isPressed)
    }
}

// MARK: - Tail Side Environment

/// Which edge of the speech bubble the tail protrudes from
enum TailSide {
    case bottom, top, left, right, none

    var paddingEdge: Edge.Set {
        switch self {
        case .bottom: return .bottom
        case .top: return .top
        case .left: return .leading
        case .right: return .trailing
        case .none: return []
        }
    }
}

private struct TailSideKey: EnvironmentKey {
    static let defaultValue: TailSide = .bottom
}

private struct TailPercentKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0.80
}

extension EnvironmentValues {
    var speechBubbleTailSide: TailSide {
        get { self[TailSideKey.self] }
        set { self[TailSideKey.self] = newValue }
    }
    /// Position along the tail's edge (0.0–1.0). For top/bottom = horizontal, for left/right = vertical.
    var speechBubbleTailPercent: CGFloat {
        get { self[TailPercentKey.self] }
        set { self[TailPercentKey.self] = newValue }
    }
}

// MARK: - Speech Bubble Shape

/// Card with brand-radius corners and a triangular tail on any of the 4 edges.
/// `tailSide` controls which edge; `tailPercent` controls position along that edge.
struct SpeechBubbleShape: Shape {
    var tailSide: TailSide = .bottom
    var tailPercent: CGFloat = 0.80
    var tailHeight: CGFloat = OverlayStyle.tailHeight
    var tailWidth: CGFloat = 14

    /// Clamped to what the body can hold, so `.infinity` draws a pill.
    var cornerRadius: CGFloat = Constants.cornerRadius
    /// The radius drawn, set from `cornerRadius` for each rect. Not private:
    /// a private stored property would hide the memberwise initializer.
    var r: CGFloat = Constants.cornerRadius

    func path(in rect: CGRect) -> Path {
        var shape = self
        let body = tailSide == .left || tailSide == .right
            ? CGSize(width: rect.width - tailHeight, height: rect.height)
            : CGSize(width: rect.width, height: rect.height - (tailSide == .none ? 0 : tailHeight))
        shape.r = max(0, min(cornerRadius, body.width / 2, body.height / 2))
        return shape.tailPath(in: rect)
    }

    private func tailPath(in rect: CGRect) -> Path {
        switch tailSide {
        case .bottom: return bottomPath(in: rect)
        case .top:    return topPath(in: rect)
        case .left:   return leftPath(in: rect)
        case .right:  return rightPath(in: rect)
        case .none:   return RoundedRectangle(cornerRadius: r).path(in: rect)
        }
    }

    // Clamp tail center along an axis so it stays inside corner radii
    private func clamp(_ value: CGFloat, length: CGFloat) -> CGFloat {
        let minV = r + tailWidth / 2
        let maxV = length - r - tailWidth / 2
        return max(minV, min(value, maxV))
    }

    private func bottomPath(in rect: CGRect) -> Path {
        let cardBottom = rect.height - tailHeight
        let tc = clamp(rect.width * tailPercent, length: rect.width)
        var p = Path()
        p.move(to: CGPoint(x: r, y: 0))
        p.addLine(to: CGPoint(x: rect.width - r, y: 0))
        p.addArc(center: CGPoint(x: rect.width - r, y: r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.width, y: cardBottom - r))
        p.addArc(center: CGPoint(x: rect.width - r, y: cardBottom - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: tc + tailWidth / 2, y: cardBottom))
        p.addLine(to: CGPoint(x: tc, y: rect.height))
        p.addLine(to: CGPoint(x: tc - tailWidth / 2, y: cardBottom))
        p.addLine(to: CGPoint(x: r, y: cardBottom))
        p.addArc(center: CGPoint(x: r, y: cardBottom - r), radius: r, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addArc(center: CGPoint(x: r, y: r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }

    private func topPath(in rect: CGRect) -> Path {
        let cardTop = tailHeight
        let tc = clamp(rect.width * tailPercent, length: rect.width)
        var p = Path()
        p.move(to: CGPoint(x: r, y: cardTop))
        p.addLine(to: CGPoint(x: tc - tailWidth / 2, y: cardTop))
        p.addLine(to: CGPoint(x: tc, y: 0))
        p.addLine(to: CGPoint(x: tc + tailWidth / 2, y: cardTop))
        p.addLine(to: CGPoint(x: rect.width - r, y: cardTop))
        p.addArc(center: CGPoint(x: rect.width - r, y: cardTop + r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.width, y: rect.height - r))
        p.addArc(center: CGPoint(x: rect.width - r, y: rect.height - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: r, y: rect.height))
        p.addArc(center: CGPoint(x: r, y: rect.height - r), radius: r, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: 0, y: cardTop + r))
        p.addArc(center: CGPoint(x: r, y: cardTop + r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }

    private func leftPath(in rect: CGRect) -> Path {
        let cardLeft = tailHeight
        let tc = clamp(rect.height * tailPercent, length: rect.height)
        var p = Path()
        p.move(to: CGPoint(x: cardLeft + r, y: 0))
        p.addLine(to: CGPoint(x: rect.width - r, y: 0))
        p.addArc(center: CGPoint(x: rect.width - r, y: r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.width, y: rect.height - r))
        p.addArc(center: CGPoint(x: rect.width - r, y: rect.height - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: cardLeft + r, y: rect.height))
        p.addArc(center: CGPoint(x: cardLeft + r, y: rect.height - r), radius: r, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        // Left edge with tail (going down to up)
        p.addLine(to: CGPoint(x: cardLeft, y: tc + tailWidth / 2))
        p.addLine(to: CGPoint(x: 0, y: tc))
        p.addLine(to: CGPoint(x: cardLeft, y: tc - tailWidth / 2))
        p.addLine(to: CGPoint(x: cardLeft, y: r))
        p.addArc(center: CGPoint(x: cardLeft + r, y: r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }

    private func rightPath(in rect: CGRect) -> Path {
        let cardRight = rect.width - tailHeight
        let tc = clamp(rect.height * tailPercent, length: rect.height)
        var p = Path()
        p.move(to: CGPoint(x: r, y: 0))
        p.addLine(to: CGPoint(x: cardRight - r, y: 0))
        p.addArc(center: CGPoint(x: cardRight - r, y: r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        // Right edge with tail (going top to bottom)
        p.addLine(to: CGPoint(x: cardRight, y: tc - tailWidth / 2))
        p.addLine(to: CGPoint(x: rect.width, y: tc))
        p.addLine(to: CGPoint(x: cardRight, y: tc + tailWidth / 2))
        p.addLine(to: CGPoint(x: cardRight, y: rect.height - r))
        p.addArc(center: CGPoint(x: cardRight - r, y: rect.height - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: r, y: rect.height))
        p.addArc(center: CGPoint(x: r, y: rect.height - r), radius: r, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addArc(center: CGPoint(x: r, y: r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

// MARK: - Shortcut Badge (reusable)

/// Small capsule badge showing {digitPrefix}N, overlaid on buttons/options when holding the modifier
struct ShortcutBadge: View {
    let index: Int
    let isSelected: Bool
    let digitPrefix: String

    var body: some View {
        Text("\(digitPrefix)\(index + 1)")
            .font(MaskoType.label)
            .foregroundStyle(CansonCeremony.panel)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(isSelected ? OverlayStyle.orange : Color.white.opacity(0.85))
            .clipShape(RoundedRectangle(cornerRadius: MaskoRadius.control, style: .continuous))
            .transition(.scale.combined(with: .opacity))
    }
}

/// Small inline badge for action shortcuts (⌘↩, ⌘Esc, ⌘M)
struct ActionBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(MaskoType.label)
            .foregroundStyle(CansonCeremony.panel)
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background(Color.white.opacity(0.75))
            .clipShape(RoundedRectangle(cornerRadius: MaskoRadius.control, style: .continuous))
            .transition(.scale.combined(with: .opacity))
    }
}

/// Permanent fine-print shortcut education at the foot of compact cards.
/// The Cmd-held ActionBadge/ShortcutBadge capsules answer "which button is
/// which" in the moment; this line is what teaches that holding Cmd does
/// anything at all - it must always be visible.
struct ShortcutHintBar: View {
    let hotkeyManager: GlobalHotkeyManager
    var isOpenTerminalFallback: Bool = false

    /// The action key glyph with the shared modifier chord stripped, so the hint
    /// can show the Control-Option prefix once instead of repeating it per item
    /// (which pushed the line onto a second row).
    private func keyOnly(_ label: String) -> String {
        let mod = hotkeyManager.digitModifierPrefix
        return label.hasPrefix(mod) ? String(label.dropFirst(mod.count)) : label
    }

    var body: some View {
        let mod = hotkeyManager.digitModifierPrefix
        // Fallback transports route every decision to openTerminal(), so
        // don't promise allow/deny.
        let primary = isOpenTerminalFallback
            ? "\(keyOnly(hotkeyManager.confirmLabel)) open terminal · \(keyOnly(hotkeyManager.dismissLabel)) close"
            : "\(keyOnly(hotkeyManager.confirmLabel)) allow · \(keyOnly(hotkeyManager.dismissLabel)) deny"
        let tap = hotkeyManager.doubleTapModifierLabel

        Text("\(mod) \(primary) · \(keyOnly(hotkeyManager.collapseLabel)) later · \(keyOnly(hotkeyManager.expandLabel)) expand · \(tap)\(tap) switch")
            .font(MaskoType.metadata)
            .foregroundStyle(OverlayStyle.textHint)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
    }
}

/// Render markdown string as AttributedString, falling back to plain text
func markdownText(_ string: String) -> Text {
    if let attributed = try? AttributedString(markdown: string, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
        return Text(attributed)
    }
    return Text(string)
}

/// Compact pill shown when user clicks "Later" — tap to re-expand
struct CollapsedRequestPill: View {
    let state: InteractionDisplayState
    let onExpand: () -> Void
    let onAllow: () -> Void
    let onDeny: () -> Void
    let onDismiss: () -> Void
    let onFocus: () -> Void
    var showShortcuts: Bool = false

    @Environment(GlobalHotkeyManager.self) private var hotkeyManager

    private var isOpenTerminalFallback: Bool {
        state.isOpenTerminalFallback
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "hand.raised.fill")
                .font(MaskoType.metadata)
                .foregroundStyle(OverlayStyle.orange)

            Text(state.toolName)
                .font(MaskoType.label)
                .tracking(Constants.headingTracking(for: 14))
                .foregroundStyle(OverlayStyle.textPrimary)

            Text(state.toolInputPreview)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(OverlayStyle.textMuted)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 0)

            if !isOpenTerminalFallback {
                Button { focusPermission() } label: {
                    Image(systemName: "terminal.fill")
                        .font(MaskoType.metadata)
                        .foregroundStyle(OverlayStyle.textHint)
                }
                .buttonStyle(.plain)
                .help("Open terminal")
            }

            if showShortcuts { ActionBadge(label: hotkeyManager.focusToggleLabel) }

            Button { onExpand() } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(MaskoType.metadata)
                    .foregroundStyle(OverlayStyle.textHint)
            }
            .buttonStyle(.plain)
            .help("Expand")

            if showShortcuts { ActionBadge(label: hotkeyManager.collapseLabel) }

            if isOpenTerminalFallback {
                Button {
                    openInTerminal()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "terminal.fill")
                            .font(MaskoType.metadata)
                        Text("Open Terminal")
                            .font(MaskoType.label)
                    }
                    .foregroundStyle(CansonCeremony.panel)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(OverlayStyle.orange)
                    .clipShape(RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall))
                }
                .buttonStyle(.plain)
            } else {
                Button { onAllow() } label: {
                    Text("Allow")
                        .font(MaskoType.label)
                        .foregroundStyle(CansonCeremony.panel)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(OverlayStyle.orange)
                        .clipShape(RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall))
                }
                .buttonStyle(.plain)

                Button { onDeny() } label: {
                    Text("Deny")
                        .font(MaskoType.label)
                        .foregroundStyle(OverlayStyle.denyText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(OverlayStyle.wellBg)
                        .contentShape(Rectangle())
                        .clipShape(RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall))
                        .overlay(RoundedRectangle(cornerRadius: Constants.cornerRadiusSmall).stroke(OverlayStyle.denyBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            Button { onDismiss() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(MaskoType.metadata)
                    .foregroundStyle(OverlayStyle.textHint)
            }
            .buttonStyle(.plain)
            .help("Dismiss from overlay")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(OverlayStyle.cardBg))
        .overlay(Capsule().strokeBorder(OverlayStyle.cardBorder, lineWidth: 1))
        .compositingGroup()
        .contentShape(Capsule())
        .onTapGesture { onExpand() }
        .onChange(of: hotkeyManager.confirmTrigger) { _, _ in
            guard showShortcuts else { return }
            ControlResponseOrigin.byShortcut {
                if isOpenTerminalFallback {
                    openInTerminal()
                } else {
                    onAllow()
                }
            }
        }
    }

    private func openInTerminal() {
        focusPermission()
    }

    private func focusPermission() {
        onFocus()
    }
}
