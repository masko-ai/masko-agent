import AppKit
import Foundation

struct MascotFacingPolicy {
    static let defaultMidpointDeadZone: CGFloat = 12

    var isFaceScreenCenterEnabled = true
    var midpointDeadZone: CGFloat = Self.defaultMidpointDeadZone

    func mirroredState(
        naturalFacing: MascotNaturalFacing,
        mascotFrame: NSRect,
        visibleScreenFrames: [NSRect],
        fallbackScreenFrame: NSRect?,
        previousMirrored: Bool
    ) -> Bool {
        guard isFaceScreenCenterEnabled else { return false }
        guard naturalFacing != .neutral, mascotFrame.width > 0, mascotFrame.height > 0 else {
            return false
        }

        let screenFrame =
            visibleScreenFrame(containing: mascotFrame, in: visibleScreenFrames)
            ?? fallbackScreenFrame
        guard let screenFrame, screenFrame.width > 0 else { return false }

        guard let shouldFaceRight = shouldFaceRight(
            mascotFrame: mascotFrame,
            screenFrame: screenFrame
        ) else {
            return previousMirrored
        }

        switch naturalFacing {
        case .left:
            return shouldFaceRight
        case .right:
            return !shouldFaceRight
        case .neutral:
            return false
        }
    }

    func visibleScreenFrame(containing mascotFrame: NSRect, in frames: [NSRect]) -> NSRect? {
        guard let firstFrame = frames.first else { return nil }

        let mascotCenter = CGPoint(x: mascotFrame.midX, y: mascotFrame.midY)
        if let screenFrame = frames.first(where: { $0.contains(mascotCenter) }) {
            return screenFrame
        }

        var largestIntersectingFrame: NSRect?
        var largestIntersectionArea: CGFloat = 0
        for screenFrame in frames {
            let intersectionArea = intersectionArea(screenFrame, mascotFrame)
            if intersectionArea > largestIntersectionArea {
                largestIntersectionArea = intersectionArea
                largestIntersectingFrame = screenFrame
            }
        }

        return largestIntersectingFrame ?? firstFrame
    }

    private func shouldFaceRight(mascotFrame: NSRect, screenFrame: NSRect) -> Bool? {
        let midpoint = screenFrame.midX
        let deadZoneMinX = midpoint - midpointDeadZone
        let deadZoneMaxX = midpoint + midpointDeadZone

        if mascotFrame.midX < deadZoneMinX {
            return true
        }
        if mascotFrame.midX > deadZoneMaxX {
            return false
        }
        return nil
    }

    private func intersectionArea(_ firstFrame: NSRect, _ secondFrame: NSRect) -> CGFloat {
        let intersection = firstFrame.intersection(secondFrame)
        guard !intersection.isNull else { return 0 }
        return max(0, intersection.width) * max(0, intersection.height)
    }
}
