import AppKit
import Foundation

enum HapticFeedbackStyle: Equatable {
    case confirm
    case align
    case adjust
}

struct HapticFeedbackRequest: Equatable {
    let style: HapticFeedbackStyle
    let source: String
    let key: String

    init(
        style: HapticFeedbackStyle,
        source: String,
        key: String? = nil
    ) {
        self.style = style
        self.source = source
        self.key = key ?? "\(source):\(style)"
    }
}

/// Plays app haptics on the trackpad. It honours the user's haptics setting
/// and drops a repeat of the same key inside the cooldown, so a drag that
/// crosses a threshold several times in a row does not buzz on every frame.
@MainActor
final class HapticFeedbackChannel {
    private let isEnabled: () -> Bool
    private let cooldown: TimeInterval
    private let now: () -> Date
    private let perform: (HapticFeedbackStyle) -> Void
    private var lastPlayedAtByKey: [String: Date] = [:]

    init(
        isEnabled: @escaping () -> Bool = {
            UserDefaults.app.object(forKey: "mascotHapticsEnabled") as? Bool ?? true
        },
        cooldown: TimeInterval = 0.15,
        now: @escaping () -> Date = Date.init,
        perform: @escaping (HapticFeedbackStyle) -> Void = { style in
            let pattern: NSHapticFeedbackManager.FeedbackPattern
            switch style {
            case .confirm:
                pattern = .alignment
            case .align:
                pattern = .alignment
            case .adjust:
                pattern = .levelChange
            }
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        }
    ) {
        self.isEnabled = isEnabled
        self.cooldown = cooldown
        self.now = now
        self.perform = perform
    }

    func request(_ request: HapticFeedbackRequest) {
        guard shouldPlay(request) else { return }
        perform(request.style)
    }

    private func shouldPlay(_ request: HapticFeedbackRequest) -> Bool {
        guard isEnabled() else { return false }
        let now = now()
        if let lastPlayedAt = lastPlayedAtByKey[request.key],
           now.timeIntervalSince(lastPlayedAt) < cooldown {
            return false
        }
        lastPlayedAtByKey[request.key] = now
        return true
    }
}
