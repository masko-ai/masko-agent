import AppKit
import Foundation

@MainActor
final class OverlayObserverBag {
    private var observers: [NSObjectProtocol] = []

    var count: Int {
        observers.count
    }

    func add(_ observer: NSObjectProtocol) {
        observers.append(observer)
    }

    func removeAll() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
    }
}
