import AppKit
import Foundation

enum MascotPlacementPolicy {
    static let defaultInset: CGFloat = 40

    static func origin(
        for preference: MascotPlacementPreference,
        panelSize: CGSize,
        screenFrame: NSRect,
        inset: CGFloat = defaultInset
    ) -> CGPoint {
        let x: CGFloat
        let y: CGFloat
        switch preference {
        case .topLeft:
            x = screenFrame.minX + inset
            y = screenFrame.maxY - panelSize.height - inset
        case .topRight:
            x = screenFrame.maxX - panelSize.width - inset
            y = screenFrame.maxY - panelSize.height - inset
        case .bottomLeft:
            x = screenFrame.minX + inset
            y = screenFrame.minY + inset
        case .bottomRight, .stayVisible:
            x = screenFrame.maxX - panelSize.width - inset
            y = screenFrame.minY + inset
        case .center:
            x = screenFrame.midX - panelSize.width / 2
            y = screenFrame.midY - panelSize.height / 2
        }
        return CGPoint(x: x, y: y)
    }
}
