import AppKit

struct MascotOverlayConstructionContext: Equatable {
    let saved: MascotOverlayConstructionSpec.SavedPreferences
    let screenFrame: NSRect
}

enum MascotOverlayConstructionSpec {
    struct SavedPreferences: Equatable {
        let sidePixels: Int
        let savedOrigin: CGPoint
        let hasSavedOrigin: Bool
    }

    /// The mascot panel alone: where it starts.
    struct MascotPanelSpec: Equatable {
        let mascotRect: NSRect
    }

    struct CompanionPanelSpec: Equatable {
        let mascotRect: NSRect
        let statsRect: NSRect
        let permissionRect: NSRect
    }

    static func mascotPanel(
        saved: SavedPreferences,
        screenFrame: NSRect
    ) -> MascotPanelSpec {
        MascotPanelSpec(mascotRect: mascotRect(saved: saved, screenFrame: screenFrame))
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
}
