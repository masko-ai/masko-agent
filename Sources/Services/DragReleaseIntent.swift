import CoreGraphics

enum DragReleaseIntent: Equatable {
    case place
    case flick(direction: CGVector, strength: CGFloat)
}
