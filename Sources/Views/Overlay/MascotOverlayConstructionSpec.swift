import AppKit

struct MascotOverlayConstructionContext: Equatable {
    let saved: MascotOverlayConstructionSpec.SavedPreferences
    let screenFrame: NSRect
}

enum MascotOverlayConstructionSpec {
    struct SavedPreferences: Equatable {
        let sidePixels: Int
        let savedOrigin: CGPoint
        let savedOpacity: Double
        let hasSavedOrigin: Bool

        init(sidePixels: Int, savedOrigin: CGPoint, savedOpacity: Double, hasSavedOrigin: Bool) {
            self.sidePixels = sidePixels
            self.savedOrigin = savedOrigin
            self.savedOpacity = savedOpacity
            self.hasSavedOrigin = hasSavedOrigin
        }
    }

    /// The mascot panel alone: where it starts and how opaque it is.
    struct MascotPanelSpec: Equatable {
        let mascotRect: NSRect
        let mascotOpacity: CGFloat
    }

    struct CompanionPanelSpec: Equatable {
        let mascotRect: NSRect
        let mascotOpacity: CGFloat
        let statsRect: NSRect
        let permissionRect: NSRect
    }

    static func mascotPanel(
        saved: SavedPreferences,
        screenFrame: NSRect
    ) -> MascotPanelSpec {
        MascotPanelSpec(
            mascotRect: mascotRect(saved: saved, screenFrame: screenFrame),
            mascotOpacity: opacity(saved.savedOpacity)
        )
    }

    static func mascotPanel(context: MascotOverlayConstructionContext) -> MascotPanelSpec {
        mascotPanel(saved: context.saved, screenFrame: context.screenFrame)
    }

    static func companionPanels(
        saved: SavedPreferences,
        screenFrame: NSRect,
        statsFittingSize: CGSize
    ) -> CompanionPanelSpec {
        let mascotRect = mascotRect(saved: saved, screenFrame: screenFrame)
        let statsRect = MascotOverlayPanelLayoutPolicy.statsRect(
            mascotRect: mascotRect,
            fittingSize: statsFittingSize
        )
        return CompanionPanelSpec(
            mascotRect: mascotRect,
            mascotOpacity: opacity(saved.savedOpacity),
            statsRect: statsRect,
            permissionRect: MascotOverlayPanelLayoutPolicy.initialPermissionRect(
                mascotRect: mascotRect,
                statsRect: statsRect
            )
        )
    }

    static func companionPanels(
        context: MascotOverlayConstructionContext,
        statsFittingSize: CGSize
    ) -> CompanionPanelSpec {
        companionPanels(
            saved: context.saved,
            screenFrame: context.screenFrame,
            statsFittingSize: statsFittingSize
        )
    }

    private static func mascotRect(
        saved: SavedPreferences,
        screenFrame: NSRect
    ) -> NSRect {
        MascotOverlayStartupPolicy.startingRect(
            savedX: saved.savedOrigin.x,
            savedY: saved.savedOrigin.y,
            hasSavedOrigin: saved.hasSavedOrigin,
            sidePixels: saved.sidePixels,
            screenFrame: screenFrame
        )
    }

    private static func opacity(_ savedOpacity: Double) -> CGFloat {
        CGFloat(savedOpacity > 0 ? savedOpacity : 1.0)
    }
}
