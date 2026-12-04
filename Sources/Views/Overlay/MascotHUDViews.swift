import AppKit
import SwiftUI

// MARK: - Stats HUD View (mascot-hosted chrome)

/// Stats pill. In the main mascot runtime this is rendered inside the shared
/// mascot overlay host, so it moves with the mascot without a separate stats
/// window.
struct StatsHUDView: View {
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
            if !displayState.isStatsAutoHidden {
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
            // The mascot's own bubble (set_bubble_style); Masko's dark one by default.
            let style = SpeechBubbleStyleStore.shared.current
            let shape = SpeechBubbleShape(
                tailSide: .bottom,
                tailPercent: 0.78,
                tailHeight: style.tail ? 7 : 0,
                tailWidth: style.tail ? 12 : 0,
                cornerRadius: style.cornerRadius
            )
            Text(displayedText.isEmpty ? speech.text : displayedText)
                .font(style.swiftUIFont())
                .foregroundStyle(Color(nsColor: style.textColor))
                .lineSpacing(2)
                .multilineTextAlignment(.center)
                .offset(y: style.tail ? -3 : 0)
                .padding(.horizontal, style.corners == .pill ? 22 : 18)
                .padding(.vertical, 12)
                .frame(width: bubbleWidth, alignment: .center)
                .frame(minHeight: 44, alignment: .center)
                .background {
                    shape
                        .fill(Color(nsColor: style.backgroundColor))
                        .overlay {
                            if style.resolvedBorderWidth > 0 {
                                shape.stroke(Color(nsColor: style.borderColor), lineWidth: style.resolvedBorderWidth)
                            }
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
