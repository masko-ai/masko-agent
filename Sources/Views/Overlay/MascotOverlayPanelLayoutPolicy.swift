import AppKit

enum MascotOverlayPanelLayoutPolicy {
    static let statsWidth: CGFloat = 180
    static let minStatsHeight: CGFloat = 20
    static let panelSpacing: CGFloat = 4
    static let initialPermissionSize = CGSize(width: 280, height: 200)

    static func statsRect(
        mascotRect: NSRect,
        fittingSize: CGSize
    ) -> NSRect {
        NSRect(
            x: mascotRect.midX - statsWidth / 2,
            y: mascotRect.maxY + panelSpacing,
            width: statsWidth,
            height: max(fittingSize.height, minStatsHeight)
        )
    }

    static func initialPermissionRect(
        mascotRect: NSRect,
        statsRect: NSRect
    ) -> NSRect {
        NSRect(
            x: mascotRect.midX - initialPermissionSize.width / 2,
            y: statsRect.maxY + panelSpacing,
            width: initialPermissionSize.width,
            height: initialPermissionSize.height
        )
    }
}
