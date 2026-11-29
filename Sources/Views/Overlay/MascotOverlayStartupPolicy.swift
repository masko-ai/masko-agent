import AppKit

enum MascotOverlayStartupPolicy {
    static let minMascotSide: CGFloat = 50

    struct ScreenFrame {
        let frame: NSRect
        let visibleFrame: NSRect
    }

    /// The visible frame of the display that holds `origin`, else the main
    /// display's. Pass nil when no origin was ever saved: (0,0) is a real
    /// position, so it must not stand for "nothing saved". Saved origins are
    /// legitimately negative on displays left of or below the main one, so
    /// there is no positivity guard.
    @MainActor
    static func visibleFrame(
        containing origin: CGPoint?,
        screens: [ScreenFrame] = NSScreen.screens.map {
            ScreenFrame(frame: $0.frame, visibleFrame: $0.visibleFrame)
        },
        mainVisibleFrame: NSRect? = NSScreen.main?.visibleFrame
    ) -> NSRect {
        if let origin, let screen = screens.first(where: { $0.frame.contains(origin) }) {
            return screen.visibleFrame
        }
        return mainVisibleFrame ?? .zero
    }

    static func startingRect(
        savedX: Double,
        savedY: Double,
        hasSavedOrigin: Bool,
        sidePixels: Int,
        screenFrame: NSRect
    ) -> NSRect {
        let side = max(CGFloat(sidePixels), minMascotSide)
        let fallbackOrigin = CGPoint(
            x: screenFrame.maxX - side - MascotPlacementPolicy.defaultInset,
            y: screenFrame.minY + MascotPlacementPolicy.defaultInset
        )
        let origin = hasSavedOrigin ? CGPoint(x: savedX, y: savedY) : fallbackOrigin
        return clampedRect(origin: origin, side: side, screenFrame: screenFrame)
    }

    static func clampedRect(origin: CGPoint, side: CGFloat, screenFrame: NSRect) -> NSRect {
        let requestedSide = max(side, minMascotSide)
        let validScreen = normalizedScreenFrame(screenFrame, minimumSide: requestedSide)
        let maxSideForScreen = max(min(validScreen.width, validScreen.height), minMascotSide)
        let clampedSide = min(requestedSide, maxSideForScreen)
        let maxX = max(validScreen.minX, validScreen.maxX - clampedSide)
        let maxY = max(validScreen.minY, validScreen.maxY - clampedSide)
        let clampedX = max(validScreen.minX, min(origin.x, maxX))
        let clampedY = max(validScreen.minY, min(origin.y, maxY))
        return NSRect(x: clampedX, y: clampedY, width: clampedSide, height: clampedSide)
    }

    private static func normalizedScreenFrame(_ screenFrame: NSRect, minimumSide: CGFloat) -> NSRect {
        if screenFrame.width > 0, screenFrame.height > 0 {
            return screenFrame
        }
        return NSRect(x: 0, y: 0, width: minimumSide, height: minimumSide)
    }
}
