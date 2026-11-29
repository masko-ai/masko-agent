import AppKit
import SwiftUI

/// What the developer debug panel and mask overlay show about the player.
@MainActor
protocol MascotDebugHUDSource: AnyObject {
    var debugTitle: String { get }
    var debugLastInput: String? { get }
    var debugLastInputTime: Date? { get }
    var debugLastResult: String? { get }
    var debugLines: [String] { get }
    var debugMaskInsets: (top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat) { get set }
}

// MARK: - Stats HUD View (mascot-hosted chrome)

/// Stats pill and debug HUD. In the main mascot runtime this is rendered inside
/// the shared mascot overlay host, so it moves with the mascot without a
/// separate stats window.
struct StatsHUDView: View {
    let debugSource: any MascotDebugHUDSource
    let agentStatsChannel: AgentStatsDisplayChannel
    let controlFocusSurface: ControlFocusSurface
    let displayState: MascotOverlayDisplayState
    let surfaceDecisionStore: MaskoSurfaceDecisionStore

    var body: some View {
        #if DEBUG
        let _ = DebugSwiftUIChanges.isEnabled ? Self._printChanges() : ()
        let _ = PerfMonitor.shared.track(.viewBodyStatsHUD)
        #endif
        VStack(spacing: 4) {
            if displayState.isDebugVisible {
                DebugHUD(source: debugSource)
            }

            #if DEBUG
            if displayState.isDebugVisible {
                PerfOverlayView()
            }
            #endif

            if displayState.isStatsVisible && !displayState.isStatsAutoHidden {
                StatsOverlayView(
                    agentStatsChannel: agentStatsChannel,
                    controlFocusSurface: controlFocusSurface
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .bottom)
        .opacity(
            surfaceDecisionStore.isVisible(MascotOverlayDisplayState.statsSurfaceDefinition.id)
                ? displayState.statsAutoHideOpacity
                : 0
        )
        .allowsHitTesting(
            surfaceDecisionStore.isVisible(MascotOverlayDisplayState.statsSurfaceDefinition.id)
                && displayState.statsAutoHideOpacity > 0.01
        )
        .animation(Motion.standard(), value: surfaceDecisionStore.revision)
        .animation(Motion.standard(), value: displayState.statsAutoHideOpacity)
    }
}

// MARK: - Permission HUD View (adaptive panel, repositions for screen edges)

/// Permission prompts in a speech bubble. Lives in its own panel that adapts position.
@Observable
final class PermissionHUDConfig {
    /// Dialog content always lays itself out at one canonical width. Scaling
    /// changes only the pixels reported to AppKit, never the width SwiftUI
    /// measures. Letting the scaled panel width become the next layout proposal
    /// creates a feedback loop (280 -> 252 -> 227 -> ...) below 100%.
    nonisolated static let unscaledLayoutWidth: CGFloat = 280

    typealias ScaleGetter = () -> Double

    private let scaleGetter: ScaleGetter

    init(
        scaleGetter: @escaping ScaleGetter = { MascotOverlayPreferences().dialogScale }
    ) {
        self.scaleGetter = scaleGetter
        let initialScale = CGFloat(scaleGetter())
        self.contentSize = CGSize(
            width: Self.unscaledLayoutWidth * initialScale,
            height: 200 * initialScale
        )
    }

    var tailSide: TailSide = .bottom
    var tailPercent: CGFloat = 0.80
    var onContentSizeChange: ((CGSize) -> Void)?
    var scale: CGFloat {
        CGFloat(scaleGetter())
    }

    /// Unscaled content size measured by GeometryReader at the canonical width.
    private(set) var unscaledSize = CGSize(
        width: PermissionHUDConfig.unscaledLayoutWidth,
        height: 200
    )

    /// Scaled content size used for panel frame.
    var contentSize: CGSize = CGSize(width: 280, height: 200) {
        didSet {
            guard abs(contentSize.width - oldValue.width) > 2
               || abs(contentSize.height - oldValue.height) > 2 else { return }
            onContentSizeChange?(contentSize)
        }
    }

    /// Accept only the natural unscaled height from SwiftUI. The width is a
    /// host contract, so a scaled outer frame can never feed a smaller width
    /// back into the next measurement pass.
    func recordUnscaledContentSize(_ measuredSize: CGSize) {
        let normalized = CGSize(
            width: Self.unscaledLayoutWidth,
            height: max(0, measuredSize.height)
        )
        if abs(normalized.height - unscaledSize.height) > 0.5 {
            unscaledSize = normalized
        }
        let expectedScaledSize = CGSize(
            width: normalized.width * scale,
            height: normalized.height * scale
        )
        guard abs(expectedScaledSize.width - contentSize.width) > 0.5
           || abs(expectedScaledSize.height - contentSize.height) > 0.5 else {
            return
        }
        contentSize = expectedScaledSize
    }
}

struct PermissionHUDView: View {
    let config: PermissionHUDConfig
    let controlSurface: ControlInteractionSurface
    let mascotSpeechSurface: MascotSpeechSurface
    let controlFocusSurface: ControlFocusSurface
    let surfaceDecisionStore: MaskoSurfaceDecisionStore
    let surfaceRehostingStore: MaskoSurfaceRehostingStore
    var body: some View {
        VStack(spacing: 4) {
            MascotSpeechBubbleView(
                surface: mascotSpeechSurface,
                surfaceDecisionStore: surfaceDecisionStore
            )
            SessionSwitcherView(surfaceDecisionStore: surfaceDecisionStore)
            NotificationsHUDView(
                controlSurface: controlSurface,
                controlFocusSurface: controlFocusSurface,
                surfaceDecisionStore: surfaceDecisionStore,
                surfaceRehostingStore: surfaceRehostingStore
            )
        }
        .fixedSize(horizontal: false, vertical: true)
        // This fixed unscaled width is intentional. The outer frame below is
        // the scaled AppKit footprint and must not become the next proposal
        // used to wrap the dialog's text.
        .frame(width: PermissionHUDConfig.unscaledLayoutWidth)
        .animation(Motion.standard(), value: surfaceDecisionStore.revision)
        .background(GeometryReader { geo in
            Color.clear
                .onAppear {
                    config.recordUnscaledContentSize(geo.size)
                }
                .onChange(of: geo.size) { _, newSize in
                    config.recordUnscaledContentSize(newSize)
                }
        })
        .scaleEffect(config.scale, anchor: .topLeading)
        .frame(
            width: config.unscaledSize.width * config.scale,
            height: config.unscaledSize.height * config.scale,
            alignment: .topLeading
        )
        .environment(\.speechBubbleTailSide, config.tailSide)
        .environment(\.speechBubbleTailPercent, config.tailPercent)
    }
}

struct MascotSpeechBubbleView: View {
    let surface: MascotSpeechSurface
    let surfaceDecisionStore: MaskoSurfaceDecisionStore
    @State private var displayedText = ""
    @State private var typingTask: Task<Void, Never>?

    var body: some View {
        if let speech = surface.current,
           surfaceDecisionStore.isVisible(MascotSpeechSurface.surfaceDefinition.id) {
            let bubbleWidth = width(for: speech.text)
            Text(displayedText.isEmpty ? speech.text : displayedText)
                .font(MaskoType.label)
                .foregroundStyle(CansonCeremony.textPrimary)
                .lineSpacing(2)
                .multilineTextAlignment(.center)
                .offset(y: -3)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .frame(width: bubbleWidth, alignment: .center)
                .frame(minHeight: 44, alignment: .center)
                .background {
                    SpeechBubbleShape(
                        tailSide: .bottom,
                        tailPercent: 0.78,
                        tailHeight: 7,
                        tailWidth: 12
                    )
                    .fill(CansonCeremony.panel)
                    .overlay {
                        SpeechBubbleShape(
                            tailSide: .bottom,
                            tailPercent: 0.78,
                            tailHeight: 7,
                            tailWidth: 12
                        )
                        .stroke(CansonCeremony.border, lineWidth: 1)
                    }
                }
                .padding(.bottom, 4)
                .transition(.scale(scale: 0.94, anchor: .bottomTrailing).combined(with: .opacity))
                .onAppear {
                    startTyping(speech)
                }
                .onChange(of: speech.id) { _, _ in
                    startTyping(speech)
                }
        }
    }

    private func width(for text: String) -> CGFloat {
        let estimatedTextWidth = CGFloat(text.count) * 8.5
        return min(280, max(160, estimatedTextWidth + 36))
    }

    private func startTyping(_ speech: MascotSpeechDisplay) {
        typingTask?.cancel()
        // Reduce Motion: show the full text immediately, no typing beat.
        let typing = speech.typing && !Motion.reduceMotion
        displayedText = typing ? "" : speech.text
        guard typing else { return }
        typingTask = Task { @MainActor in
            var next = ""
            for character in speech.text {
                guard !Task.isCancelled else { return }
                next.append(character)
                displayedText = next
                try? await Task.sleep(nanoseconds: 22_000_000)
            }
        }
    }
}

// MARK: - Mask Debug Overlay

/// Shows the computed mask bounding box as a colored rectangle over the mascot.
/// Green border = visible area (where opaque pixels are).
/// Red areas = transparent padding (insets).
struct MaskDebugOverlay: View {
    let insets: (top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat)

    var body: some View {
        GeometryReader { geo in
            let t = insets.top
            let b = insets.bottom
            let l = insets.left
            let r = insets.right

            ZStack {
                // Red tint on transparent padding areas
                VStack(spacing: 0) {
                    Color.red.opacity(0.3).frame(height: t)
                    Spacer()
                    Color.red.opacity(0.3).frame(height: b)
                }
                HStack(spacing: 0) {
                    Color.red.opacity(0.3).frame(width: l)
                    Spacer()
                    Color.red.opacity(0.3).frame(width: r)
                }

                // Green border around visible area
                Rectangle()
                    .stroke(Color.green, lineWidth: 1)
                    .padding(.top, t)
                    .padding(.bottom, b)
                    .padding(.leading, l)
                    .padding(.trailing, r)

                // Inset labels
                VStack {
                    Text("t:\(Int(t))")
                        .offset(y: t / 2)
                    Spacer()
                    Text("b:\(Int(b))")
                        .offset(y: -b / 2)
                }
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(.yellow)
            }
        }
    }
}

// MARK: - Debug HUD

/// Semi-transparent overlay showing the mascot engine's status
struct DebugHUD: View {
    let source: any MascotDebugHUDSource

    var body: some View {
        #if DEBUG
        let _ = DebugSwiftUIChanges.isEnabled ? Self._printChanges() : ()
        let _ = PerfMonitor.shared.track(.viewBodyDebugHUD)
        #endif
        VStack(alignment: .leading, spacing: 2) {
            Text(source.debugTitle)
                .fontWeight(.bold)

            if let lastInput = source.debugLastInput {
                let ago = timeAgo(source.debugLastInputTime)
                Text("\(lastInput) \(ago)")
                    .foregroundStyle(.white.opacity(0.7))
            }

            if let result = source.debugLastResult {
                Text(result)
                    .foregroundStyle(result.contains("Matched") ? .green : .orange)
            }

            if !source.debugLines.isEmpty {
                Divider().background(.white.opacity(0.3))
                ForEach(source.debugLines, id: \.self) { line in
                    Text(line)
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
        }
        .font(.system(size: 9, design: .monospaced))
        .foregroundStyle(.green)
        .padding(6)
        .background(Color.black.opacity(0.6))
        .cornerRadius(4)
        .padding(4)
        .allowsHitTesting(false)
    }

    private func timeAgo(_ date: Date?) -> String {
        guard let date else { return "" }
        let seconds = Int(-date.timeIntervalSinceNow)
        if seconds < 1 { return "now" }
        if seconds < 60 { return "\(seconds)s ago" }
        return "\(seconds / 60)m ago"
    }
}

