import Foundation

struct MascotOverlayPreferences {
    private enum Keys {
        static let overlayEnabled = "overlay_enabled"
        static let hasActivatedMascot = "hasActivatedMascot"
        static let overlayConfig = "overlay_config"
        static let sizePixels = "overlay_size"
        static let opacity = "overlay_opacity"
        static let dialogScale = "permission_panel_scale"
        static let autoHideDelay = "auto_hide_delay"
        static let originX = "overlay_x"
        static let originY = "overlay_y"
        static let snoozeEndDate = "snooze_end_date"
        static let showDebug = "overlay_show_debug"
        static let showStats = "overlay_show_stats"
        static let faceScreenCenter = "overlay_face_screen_center"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .app) {
        self.defaults = defaults
    }

    private func accountScopedKey(_ base: String) -> String {
        guard let userId = LocalStorage.currentUserId, !userId.isEmpty else { return base }
        return "\(base).\(userId)"
    }

    private func migrateLegacyValue<T>(from base: String, to scopedKey: String, read: (String) -> T?, write: (String, T) -> Void) {
        guard read(scopedKey) == nil, let legacy = read(base) else { return }
        write(scopedKey, legacy)
        defaults.removeObject(forKey: base)
    }

    var isOverlayEnabled: Bool {
        get {
            let key = accountScopedKey(Keys.overlayEnabled)
            migrateLegacyValue(
                from: Keys.overlayEnabled,
                to: key,
                read: { defaults.object(forKey: $0) != nil ? defaults.bool(forKey: $0) : nil },
                write: { defaults.set($1, forKey: $0) }
            )
            return defaults.object(forKey: key) != nil
                ? defaults.bool(forKey: key)
                : false
        }
        nonmutating set {
            defaults.set(newValue, forKey: accountScopedKey(Keys.overlayEnabled))
        }
    }

    var hasActivatedMascot: Bool {
        let key = accountScopedKey(Keys.hasActivatedMascot)
        migrateLegacyValue(
            from: Keys.hasActivatedMascot,
            to: key,
            read: { defaults.object(forKey: $0) != nil ? defaults.bool(forKey: $0) : nil },
            write: { defaults.set($1, forKey: $0) }
        )
        return defaults.bool(forKey: key)
    }

    func markMascotActivated() {
        defaults.set(true, forKey: accountScopedKey(Keys.hasActivatedMascot))
    }

    func clearMascotActivationState() {
        defaults.removeObject(forKey: accountScopedKey(Keys.hasActivatedMascot))
    }

    var overlayConfigData: Data? {
        get {
            let key = accountScopedKey(Keys.overlayConfig)
            migrateLegacyValue(
                from: Keys.overlayConfig,
                to: key,
                read: { defaults.data(forKey: $0) },
                write: { defaults.set($1, forKey: $0) }
            )
            return defaults.data(forKey: key)
        }
        nonmutating set {
            let key = accountScopedKey(Keys.overlayConfig)
            if let newValue {
                defaults.set(newValue, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }

    func clearOverlayRestoreState() {
        overlayConfigData = nil
    }

    func clearMascotRestoreState() {
        clearOverlayRestoreState()
        clearMascotActivationState()
    }

    var sizePixels: Int {
        get {
            let saved = defaults.integer(forKey: Keys.sizePixels)
            guard saved > 0 else { return OverlaySize.medium.rawValue }
            return max(
                OverlaySize.minimumCustomPixels,
                min(OverlaySize.maximumCustomPixels, saved)
            )
        }
        nonmutating set {
            defaults.set(
                max(
                    OverlaySize.minimumCustomPixels,
                    min(OverlaySize.maximumCustomPixels, newValue)
                ),
                forKey: Keys.sizePixels
            )
        }
    }


    var opacity: Double {
        get {
            let saved = defaults.double(forKey: Keys.opacity)
            return saved > 0 ? saved : 1
        }
        nonmutating set {
            defaults.set(newValue, forKey: Keys.opacity)
        }
    }

    var storedOpacity: Double {
        defaults.double(forKey: Keys.opacity)
    }

    var dialogScale: Double {
        get {
            let saved = defaults.double(forKey: Keys.dialogScale)
            return saved > 0 ? saved : 1
        }
        nonmutating set {
            defaults.set(max(0.8, min(newValue, 2.5)), forKey: Keys.dialogScale)
        }
    }

    var autoHideDelay: TimeInterval {
        get {
            let saved = defaults.double(forKey: Keys.autoHideDelay)
            return saved >= 0 && defaults.object(forKey: Keys.autoHideDelay) != nil ? saved : 15
        }
        nonmutating set {
            defaults.set(newValue, forKey: Keys.autoHideDelay)
        }
    }

    var savedOrigin: CGPoint {
        CGPoint(
            x: defaults.double(forKey: Keys.originX),
            y: defaults.double(forKey: Keys.originY)
        )
    }

    /// Whether an origin was ever saved. Saved origins can legitimately be
    /// zero or negative (mascot parked at the bottom-left screen edge, or a
    /// display left of/below the main one), so presence must come from the
    /// store, not from the coordinate values.
    var hasSavedOrigin: Bool {
        defaults.object(forKey: Keys.originX) != nil
    }

    func saveOrigin(_ origin: CGPoint) {
        defaults.set(origin.x, forKey: Keys.originX)
        defaults.set(origin.y, forKey: Keys.originY)
    }

    var snoozeEndDate: Date? {
        get {
            let timestamp = defaults.double(forKey: Keys.snoozeEndDate)
            return timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
        }
        nonmutating set {
            if let newValue {
                defaults.set(newValue.timeIntervalSince1970, forKey: Keys.snoozeEndDate)
            } else {
                defaults.removeObject(forKey: Keys.snoozeEndDate)
            }
        }
    }

    var isDebugVisible: Bool {
        get {
            defaults.bool(forKey: Keys.showDebug)
        }
        nonmutating set {
            defaults.set(newValue, forKey: Keys.showDebug)
        }
    }

    var isStatsVisible: Bool {
        get {
            defaults.object(forKey: Keys.showStats) != nil
                ? defaults.bool(forKey: Keys.showStats)
                : true
        }
        nonmutating set {
            defaults.set(newValue, forKey: Keys.showStats)
        }
    }

    var isFaceScreenCenterEnabled: Bool {
        get {
            defaults.object(forKey: Keys.faceScreenCenter) != nil
                ? defaults.bool(forKey: Keys.faceScreenCenter)
                : true
        }
        nonmutating set {
            defaults.set(newValue, forKey: Keys.faceScreenCenter)
        }
    }
}
