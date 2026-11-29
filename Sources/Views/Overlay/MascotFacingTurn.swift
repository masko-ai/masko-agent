import SwiftUI

/// Mirrors the mascot to face the screen center, with a quick 3D half-turn
/// when it changes side (an instant flip with Reduce Motion). Shared by the
/// player's view and the old engine's view.
struct MascotFacingTurn: ViewModifier {
    let displayState: MascotOverlayDisplayState
    @State private var hasInitializedFacing = false
    @State private var renderedFacingMirrored = false
    @State private var turnProgress: CGFloat = 0
    @State private var turnDirection: CGFloat = 1
    @State private var turnAroundTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        let resolvedFacingMirrored = hasInitializedFacing
            ? renderedFacingMirrored
            : displayState.isFacingMirrored
        content
            .scaleEffect(
                x: resolvedFacingMirrored
                    ? -mascotScale
                    : mascotScale,
                y: mascotVerticalScale,
                anchor: .center
            )
            .rotation3DEffect(
                .degrees(Double(turnProgress * turnDirection * 32)),
                axis: (x: 0, y: 1, z: 0),
                perspective: 0.48
            )
            .rotationEffect(.degrees(Double(turnProgress * turnDirection * 1.2)))
            .offset(y: mascotLift)
            .onAppear {
                initializeRenderedFacingIfNeeded()
            }
            .onChange(of: displayState.isFacingMirrored) { _, mirrored in
                animateFacingChange(to: mirrored)
            }
            .onDisappear {
                turnAroundTask?.cancel()
            }
    }

    private var mascotScale: CGFloat {
        1 - turnProgress * 0.92
    }

    private var mascotVerticalScale: CGFloat {
        1 + turnProgress * 0.045
    }

    private var mascotLift: CGFloat {
        -turnProgress * 5
    }

    private func initializeRenderedFacingIfNeeded() {
        guard !hasInitializedFacing else { return }
        renderedFacingMirrored = displayState.isFacingMirrored
        hasInitializedFacing = true
    }

    private func animateFacingChange(to mirrored: Bool) {
        initializeRenderedFacingIfNeeded()
        turnAroundTask?.cancel()
        guard renderedFacingMirrored != mirrored else {
            withAnimation(Motion.standard(0.12)) {
                turnProgress = 0
            }
            return
        }

        if Motion.reduceMotion {
            renderedFacingMirrored = mirrored
            turnProgress = 0
            return
        }

        turnDirection = mirrored ? -1 : 1
        withAnimation(turnInAnimation) {
            turnProgress = 1
        }
        turnAroundTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            renderedFacingMirrored = mirrored
            withAnimation(turnOutAnimation) {
                turnProgress = 0
            }
        }
    }

    private var turnInAnimation: Animation? {
        Motion.reduceMotion ? nil : .timingCurve(0.55, 0, 1, 0.45, duration: 0.12)
    }

    private var turnOutAnimation: Animation? {
        Motion.reduceMotion ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.28)
    }
}
