import AppKit
import Foundation

enum MascotHUDLayoutPolicy {
    struct PermissionLayout: Equatable {
        let rect: NSRect
        let tailSide: TailSide
        let tailPercent: CGFloat
    }

    static let gap: CGFloat = 4
    static let minimumPermissionWidth: CGFloat = 280
    static let minimumContentHeight: CGFloat = 10
    /// Panels never sit flush against a screen edge.
    static let edgeInset: CGFloat = 12

    static func permissionLayout(
        mascotFrame: NSRect,
        statsFrame: NSRect?,
        contentSize: CGSize,
        screenFrame: NSRect
    ) -> PermissionLayout? {
        guard contentSize.height > minimumContentHeight else { return nil }

        let permissionSize = CGSize(
            width: max(contentSize.width, minimumPermissionWidth),
            height: contentSize.height
        )
        let statsTop = statsFrame?.maxY ?? mascotFrame.maxY

        var origin = CGPoint.zero
        var tailSide: TailSide = .bottom
        var tailPercent: CGFloat = 0.80

        let aboveY = statsTop + gap
        if aboveY + permissionSize.height <= screenFrame.maxY {
            origin = CGPoint(
                x: max(
                    screenFrame.minX + edgeInset,
                    min(mascotFrame.midX - permissionSize.width / 2, screenFrame.maxX - permissionSize.width - edgeInset)
                ),
                y: aboveY
            )
            tailSide = .bottom
            tailPercent = (mascotFrame.midX - origin.x) / permissionSize.width
        } else {
            let leftX = mascotFrame.minX - permissionSize.width - gap
            let rightX = mascotFrame.maxX + gap
            let leftFits = leftX >= screenFrame.minX + edgeInset
            let rightFits = rightX + permissionSize.width <= screenFrame.maxX - edgeInset
            let preferLeft = mascotFrame.midX > screenFrame.midX

            if (preferLeft && leftFits) || (!rightFits && leftFits) {
                let y = max(screenFrame.minY + edgeInset, min(statsTop - permissionSize.height, screenFrame.maxY - edgeInset - permissionSize.height))
                origin = CGPoint(x: leftX, y: y)
                tailSide = .right
                tailPercent = 1.0 - ((mascotFrame.midY - origin.y) / permissionSize.height)
            } else if rightFits {
                let y = max(screenFrame.minY + edgeInset, min(statsTop - permissionSize.height, screenFrame.maxY - edgeInset - permissionSize.height))
                origin = CGPoint(x: rightX, y: y)
                tailSide = .left
                tailPercent = 1.0 - ((mascotFrame.midY - origin.y) / permissionSize.height)
            } else {
                let belowY = mascotFrame.minY - permissionSize.height - gap
                origin = CGPoint(
                    x: max(
                        screenFrame.minX + edgeInset,
                        min(mascotFrame.midX - permissionSize.width / 2, screenFrame.maxX - permissionSize.width - edgeInset)
                    ),
                    y: max(screenFrame.minY, belowY)
                )
                tailSide = .top
                tailPercent = (mascotFrame.midX - origin.x) / permissionSize.width
            }
        }

        return PermissionLayout(
            rect: NSRect(origin: origin, size: permissionSize),
            tailSide: tailSide,
            tailPercent: max(0.15, min(tailPercent, 0.85))
        )
    }
}
