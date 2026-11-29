import AppKit
import SwiftUI

/// Centered white tile shown while a mascot launch prepares its first frame:
/// a Daidai arc spinning over a faint Canson track. Under Reduce Motion the
/// arc holds still and pulses opacity instead.
struct MascotStartingShellView: View {
    @Bindable var activity: VideoPreparationActivityCenter
    let activationId: UUID

    var body: some View {
        GeometryReader { proxy in
            let side = min(156, max(116, min(proxy.size.width, proxy.size.height) * 0.62))
            ZStack {
                Color.clear

                MascotMediaLoadingCard(
                    progress: currentActivationProgress,
                    title: currentActivationName.map { "Getting \($0) ready" }
                        ?? "Getting mascot ready",
                    timelineContext: MascotMediaLoaderLogContext(
                        source: .activationShell,
                        activationId: activationId,
                        mascotName: currentActivationName ?? "Mascot",
                        progress: currentActivationProgress
                    )
                )
                .frame(width: side, height: side)
            }
        }
        .allowsHitTesting(false)
    }

    private var currentActivationName: String? {
        activity.activationId == activationId ? activity.activationName : nil
    }

    private var currentActivationProgress: VideoPreparationProgress? {
        activity.activationId == activationId ? activity.activationProgress : nil
    }
}

/// The single loading treatment used both before the runtime exists and while
/// an already-visible mascot prepares local media for its next animation.
struct MascotMediaLoadingCard: View {
    let progress: VideoPreparationProgress?
    let title: String
    let timelineContext: MascotMediaLoaderLogContext
    @State private var isRotating = false
    @State private var isPulsing = false
    @State private var presentationId = UUID().uuidString
    @State private var appearedAt: Date?
    @State private var appearedContext: MascotMediaLoaderLogContext?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Constants.cornerRadiusMarketplaceCard, style: .continuous)
                .fill(CansonCeremony.panel)
                .overlay(
                    RoundedRectangle(cornerRadius: Constants.cornerRadiusMarketplaceCard, style: .continuous)
                        .stroke(CansonCeremony.border, lineWidth: 1)
                )

            VStack(spacing: 10) {
                if let fraction = progress?.fractionCompleted {
                    ProgressView(value: fraction)
                        .progressViewStyle(.circular)
                        .tint(Constants.orangePrimary)
                        .controlSize(.large)
                } else {
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.14), lineWidth: 6)
                            .frame(width: 58, height: 58)

                        Circle()
                            .trim(from: 0.02, to: 0.24)
                            .stroke(
                                Constants.orangePrimary,
                                style: StrokeStyle(lineWidth: 6, lineCap: .round)
                            )
                            .frame(width: 58, height: 58)
                            .rotationEffect(.degrees(isRotating ? 360 : 0))
                            .opacity(isPulsing ? 0.4 : 1)
                    }
                }

                Text(title)
                    .font(MaskoType.metadata)
                    .foregroundStyle(CansonCeremony.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
            }
        }
        .onAppear {
            if appearedAt == nil {
                appearedAt = Date()
                appearedContext = timelineContext
                MascotMediaLoaderTimeline.visibilityChanged(
                    visible: true,
                    presentationId: presentationId,
                    context: timelineContext
                )
            }
            if Motion.reduceMotion {
                // Static arc with a slow opacity pulse - no rotation.
                withAnimation(.easeInOut(duration: Motion.slow).repeatForever(autoreverses: true)) {
                    isPulsing = true
                }
            } else {
                withAnimation(.linear(duration: Motion.glacial).repeatForever(autoreverses: false)) {
                    isRotating = true
                }
            }
        }
        .onDisappear {
            guard let appearedAt else { return }
            let durationMilliseconds = max(0, Int(Date().timeIntervalSince(appearedAt) * 1_000))
            let dismissalContext = (appearedContext ?? timelineContext)
                .withProgress(timelineContext.progress)
            MascotMediaLoaderTimeline.visibilityChanged(
                visible: false,
                presentationId: presentationId,
                context: dismissalContext,
                durationMilliseconds: durationMilliseconds
            )
            self.appearedAt = nil
            appearedContext = nil
            presentationId = UUID().uuidString
        }
    }
}

@MainActor
final class MascotStartingShell {
    private var panel: OverlayPanel?
    private weak var hostedPanel: OverlayPanel?
    private weak var scheduledHostedPanel: OverlayPanel?
    private var scheduledTask: Task<Void, Never>?
    private var activeToken: UUID?
    private var standaloneMascotOrigin: CGPoint?

    func schedule(
        activationId: UUID,
        context: MascotOverlayConstructionContext,
        mascotName: String,
        initialVideoKey: String?,
        hostedIn reusablePanel: OverlayPanel? = nil,
        onPositionChanged: ((CGPoint) -> Void)? = nil,
        delayNanoseconds: UInt64 = 200_000_000
    ) {
        dismiss()
        standaloneMascotOrigin = nil
        VideoPreparationActivityCenter.shared.beginActivation(
            id: activationId,
            name: mascotName,
            key: initialVideoKey
        )
        scheduledHostedPanel = reusablePanel
        activeToken = activationId

        scheduledTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard let self,
                  !Task.isCancelled,
                  activeToken == activationId else { return }

            let activity = VideoPreparationActivityCenter.shared
            while !activity.shouldPresentActivationLoader(for: activationId) {
                guard activity.activationId == activationId,
                      activity.activationName != nil,
                      activity.activationProgress != .ready(cacheHit: true),
                      activity.activationProgress != .failed,
                      !Task.isCancelled,
                      activeToken == activationId else { return }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }

            let spec = MascotOverlayConstructionSpec.mascotPanel(context: context)
            let shellRect = Self.shellRect(for: spec.mascotRect, screenFrame: context.screenFrame)
            let controller = TransparentHostingController(
                rootView: MascotStartingShellView(
                    activity: VideoPreparationActivityCenter.shared,
                    activationId: activationId
                )
            )
            controller.sizingOptions = []

            if let reusablePanel {
                // The previous mascot's alpha mask may currently make most of
                // the panel click-through. A loading card is a full-panel drag
                // target until the new runtime publishes its own mask.
                reusablePanel.updateMascotHitTestRegion(nil)
                reusablePanel.isMovableByWindowBackground = true
                reusablePanel.contentView = controller.view
                reusablePanel.contentViewController = controller
                self.hostedPanel = reusablePanel
                return
            }

            let panel = OverlayPanel(contentRect: shellRect)
            panel.alphaValue = spec.mascotOpacity
            panel.isMovableByWindowBackground = true
            panel.contentView = controller.view
            panel.contentViewController = controller
            panel.ignoresMouseEvents = false
            panel.onDragEnded = { origin in
                let delta = CGPoint(
                    x: origin.x - shellRect.origin.x,
                    y: origin.y - shellRect.origin.y
                )
                onPositionChanged?(
                    CGPoint(x: spec.mascotRect.origin.x + delta.x, y: spec.mascotRect.origin.y + delta.y)
                )
                self.standaloneMascotOrigin = CGPoint(
                    x: spec.mascotRect.origin.x + delta.x,
                    y: spec.mascotRect.origin.y + delta.y
                )
            }
            panel.orderFrontRegardless()
            SkyLightOperator.shared.delegateWindow(panel)

            self.panel = panel
        }
    }

    /// A mascot panel is about to receive the real runtime view. Remove the
    /// standalone shell (if any) so the runtime can continue with the same
    /// centered card until its first frame is ready.
    func runtimeWillCommit(activationId: UUID) {
        guard activeToken == activationId else { return }
        scheduledTask?.cancel()
        scheduledTask = nil
        hostedPanel = nil
        scheduledHostedPanel = nil
        panel?.close()
        panel = nil
    }

    /// Carries a standalone loading card drag into the real mascot panel
    /// without asking the launch surface to rebuild the rest of its context.
    func contextAdjustedForShellDrag(
        _ context: MascotOverlayConstructionContext
    ) -> MascotOverlayConstructionContext {
        guard let standaloneMascotOrigin else { return context }
        return MascotOverlayConstructionContext(
            saved: MascotOverlayConstructionSpec.SavedPreferences(
                sidePixels: context.saved.sidePixels,
                savedOrigin: standaloneMascotOrigin,
                savedOpacity: context.saved.savedOpacity,
                hasSavedOrigin: true
            ),
            screenFrame: context.screenFrame
        )
    }

    func dismiss(activationId: UUID? = nil) {
        if let activationId, activeToken != activationId { return }
        scheduledTask?.cancel()
        scheduledTask = nil
        activeToken = nil
        hostedPanel = nil
        scheduledHostedPanel = nil
        panel?.close()
        panel = nil
        standaloneMascotOrigin = nil
        VideoPreparationActivityCenter.shared.finishActivation(id: activationId)
    }

    private static func shellRect(for mascotRect: NSRect, screenFrame: NSRect) -> NSRect {
        let side: CGFloat = min(156, max(116, mascotRect.width * 0.62))
        let origin = CGPoint(
            x: mascotRect.midX - side / 2,
            y: mascotRect.midY - side / 2
        )
        return MascotOverlayStartupPolicy.clampedRect(origin: origin, side: side, screenFrame: screenFrame)
    }
}
