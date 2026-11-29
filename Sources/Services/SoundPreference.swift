import Foundation

/// The menu bar's Mute: when on, the mascot's clip voices, the edge sounds
/// Masko plays itself and the sound of Masko's macOS notifications stay
/// silent. Saved in the app's defaults.
///
/// Performance: one defaults read at launch, one write per change; live
/// players hear about a change through one notification.
@Observable
@MainActor
final class SoundPreference {
    static let shared = SoundPreference()

    /// Posted when `isMuted` changes, so live players apply it at once.
    static let didChange = Notification.Name("masko.sound.preferenceDidChange")

    private nonisolated static let mutedKey = "soundMuted"

    /// The saved Mute, read from any thread (the notification sender runs
    /// off the main actor).
    nonisolated static func isMutedInDefaults(_ defaults: UserDefaults = .app) -> Bool {
        defaults.bool(forKey: mutedKey)
    }
    @ObservationIgnored private let defaults: UserDefaults

    var isMuted: Bool {
        didSet {
            guard oldValue != isMuted else { return }
            defaults.set(isMuted, forKey: Self.mutedKey)
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    init(defaults: UserDefaults = .app) {
        self.defaults = defaults
        self.isMuted = defaults.bool(forKey: Self.mutedKey)
    }
}
