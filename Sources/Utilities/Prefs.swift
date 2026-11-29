import Foundation

extension UserDefaults {
    /// The app's persistent key-value store, pinned to the production
    /// bundle ID (`com.masko.agent`) so preferences are consistent
    /// whether the app launches from a signed `.app` or from `swift run`.
    ///
    /// Using `.standard` instead means UserDefaults picks its domain from
    /// whatever `Bundle.main.bundleIdentifier` resolves to at launch.
    /// For SwiftPM-built executables that's the executable name (`masko`),
    /// for the packaged `.app` it's `com.masko.agent`, and those files
    /// are *different plists*. That caused sign-in state to silently
    /// disappear when switching between `swift run` and the `.app`.
    ///
    /// Every `UserDefaults.app` call site and every `@AppStorage`
    /// declaration in the codebase routes through `.app` so there's one
    /// source of truth no matter how the app is launched.
    static let app: UserDefaults = {
        let defaults: UserDefaults
        if NSClassFromString("XCTest") != nil {
            // Test isolation: use a PID-scoped suite so concurrent XCTest
            // runs don't contaminate each other or the real app's plist.
            let suite = "com.masko.agent.tests.\(ProcessInfo.processInfo.processIdentifier)"
            defaults = UserDefaults(suiteName: suite) ?? .standard
            // Wipe any residue left over from a crashed previous run with
            // the same PID so each test process starts clean.
            for key in defaults.dictionaryRepresentation().keys {
                defaults.removeObject(forKey: key)
            }
        } else {
            // Never Masko for Mac's `com.masko.desktop`: both apps can run on
            // one Mac and must not share sign-in, hooks state or settings.
            defaults = UserDefaults(suiteName: AppIdentity.releaseBundleIdentifier) ?? .standard
        }

        // Register fallbacks here — at first access — so any reader sees the
        // intended defaults regardless of SwiftUI / AppDelegate lifecycle
        // order. Previously these were registered in
        // `AppDelegate.applicationWillFinishLaunching`, but that runs AFTER
        // SwiftUI evaluates `@State` initializers in some launch paths,
        // leaving stored properties like `OverlayManager.isOverlayEnabled`
        // reading the unregistered Bool default (false). Result: a brand-
        // new user activated a mascot, the lookup succeeded, but
        // `showOverlayWithConfig` silently bailed at the
        // `guard isOverlayEnabled` check.
        defaults.register(defaults: [
            "overlay_enabled": true,
            "analytics_enabled": true,
            "mascotHapticsEnabled": true,
            "mascotContinuousGrabHapticsEnabled": false,
        ])

        return defaults
    }()
}
