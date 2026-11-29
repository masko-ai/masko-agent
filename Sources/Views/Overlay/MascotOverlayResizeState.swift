import Foundation

@MainActor
@Observable
final class MascotOverlayResizeState {
    private let preferences: MascotOverlayPreferences
    private(set) var sizePixels: Int
    /// True while the mascot shows its drag handle. Never saved, so a quit
    /// mid-resize can not leave the handle on at the next launch.
    private(set) var isResizeModeEnabled = false

    init(preferences: MascotOverlayPreferences = MascotOverlayPreferences()) {
        self.preferences = preferences
        sizePixels = preferences.sizePixels
    }

    func setPersistentSize(_ pixels: Int) {
        sizePixels = pixels
        preferences.sizePixels = pixels
    }

    /// The size while the handle is dragged, saved only when the drag ends.
    func setLiveSize(_ pixels: Int) {
        sizePixels = pixels
    }

    func startResizeMode() {
        isResizeModeEnabled = true
    }

    func stopResizeMode() {
        isResizeModeEnabled = false
    }
}
