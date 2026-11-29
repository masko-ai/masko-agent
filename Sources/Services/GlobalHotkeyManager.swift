import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Semantic keyboard commands emitted by the host event tap. Surface owners
/// decide what a command means; the event tap never calls card-specific UI
/// behavior directly.
enum MaskoSurfaceCommand: Equatable, Sendable {
    case next
    case previous
    case confirm
    case exit
    case select(Int)
    case focus
    case expand
    case collapse
}

// MARK: - Thread-safe state shared between main actor and CGEvent callback

/// Holds the callback snapshot used by the CGEvent tap. Values that AppKit
/// updates independently of the tap use an explicit synchronization boundary.
final class HotkeySharedState: @unchecked Sendable {
    /// Shortcut mechanics declared by the visible surface command route.
    var surfaceCommandPolicyRaw: UInt32 = 0

    /// A modal route must be checked before an older key window's local route.
    /// This is the event tap's only ownership fact; target selection stays in
    /// the surface command router.
    var surfaceCommandIsModal = false

    /// mach_absolute_time when an ASYNC card (toast/request) last appeared.
    /// Card shortcuts stay disarmed for a short window after this so a
    /// keystroke committed to another app can't land on a card that popped
    /// up mid-press (the browser security-dialog enable-delay pattern).
    var cardAppearedAtMachTime: UInt64 = 0

    /// Number of active sessions.
    var activeSessionCount: Int32 = 0

    /// Window number of the key panel that owns a local command route. A key
    /// mascot or decorative panel is deliberately absent from this handoff.
    private let localCommandWindowLock = NSLock()
    private var localCommandWindowNumber: Int?
    private var localCommandSurfaceID: String?
    private var activeCommandSurfaceID: String?

    func setLocalCommandWindow(_ windowNumber: Int?, surfaceID: String? = nil) {
        localCommandWindowLock.lock()
        localCommandWindowNumber = windowNumber
        localCommandSurfaceID = windowNumber == nil ? nil : surfaceID
        localCommandWindowLock.unlock()
    }

    func clearLocalCommandWindow(_ windowNumber: Int) {
        localCommandWindowLock.lock()
        if localCommandWindowNumber == windowNumber {
            localCommandWindowNumber = nil
            localCommandSurfaceID = nil
        }
        localCommandWindowLock.unlock()
    }

    func hasLocalCommandWindow() -> Bool {
        localCommandWindowLock.lock()
        defer { localCommandWindowLock.unlock() }
        return localCommandWindowNumber != nil
    }

    func setActiveCommandSurface(_ surfaceID: String?) {
        localCommandWindowLock.lock()
        activeCommandSurfaceID = surfaceID
        localCommandWindowLock.unlock()
    }

    func localRouteOwnsActiveCommand() -> Bool {
        localCommandWindowLock.lock()
        defer { localCommandWindowLock.unlock() }
        guard localCommandWindowNumber != nil,
              let localCommandSurfaceID,
              let activeCommandSurfaceID else { return false }
        return localCommandSurfaceID == activeCommandSurfaceID
    }

    /// Whether the configured double-tap modifier is currently held.
    var doubleTapModHeld = false

    // Double-tap detection state
    /// Mach absolute time of last modifier release (for double-tap detection).
    var lastDoubleTapModReleaseTime: UInt64 = 0
    /// True if the modifier was pressed and released without any other key or
    /// other modifier being pressed (i.e., a clean solitary tap).
    var doubleTapModSolitary = false

    /// Which modifier to treat as the double-tap / badge-reveal trigger.
    /// Defaults to Cmd; Apply to All updates this when the user picks a
    /// single-modifier combo.
    var doubleTapModifierRaw: UInt64 = CGEventFlags.maskCommand.rawValue

    /// The configured focus-toggle key code (default: 46 = M).
    var keyCode: Int64 = 46

    /// The configured focus-toggle modifier flags raw value.
    var modifiersRaw: UInt64 = CGEventFlags.maskCommand.rawValue

    /// Hide/show-mascot shortcut (default ⌃⌥H — keyCode 4 = H).
    var hideKeyCode: Int64 = 4
    var hideModifiersRaw: UInt64 = CGEventFlags([.maskControl, .maskAlternate]).rawValue

    // MARK: - Card shortcuts (each independently rebindable)

    /// Master switch for card shortcut interception. When false, all card
    /// shortcut keystrokes pass through to the focused app.
    var cardShortcutsEnabled: Bool = true

    /// Modifier flags applied to ⌘1-9 digit shortcuts. The digits themselves
    /// are fixed because "button 1" is semantically tied to "the 1 key".
    var digitModifierRaw: UInt64 = CGEventFlags.maskCommand.rawValue

    /// Confirm action — default ⌘Return (keyCode 36).
    var confirmKeyCode: Int64 = 36
    var confirmModifiersRaw: UInt64 = CGEventFlags.maskCommand.rawValue

    /// Dismiss action — default ⌘Escape (keyCode 53).
    var dismissKeyCode: Int64 = 53
    var dismissModifiersRaw: UInt64 = CGEventFlags.maskCommand.rawValue

    /// Expand permission card — default ⌘P (keyCode 35).
    /// Card-context "jump to running agent" (default ⌃M — keyCode 46).
    var cardFocusKeyCode: Int64 = 46
    var cardFocusModifiersRaw: UInt64 = CGEventFlags.maskControl.rawValue

    var expandKeyCode: Int64 = 35
    var expandModifiersRaw: UInt64 = CGEventFlags.maskCommand.rawValue

    /// Collapse permission card — default ⌘L (keyCode 37).
    var collapseKeyCode: Int64 = 37
    var collapseModifiersRaw: UInt64 = CGEventFlags.maskCommand.rawValue

    var surfaceShortcutConfiguration: MaskoSurfaceShortcutConfiguration {
        MaskoSurfaceShortcutConfiguration(
            cardShortcutsEnabled: cardShortcutsEnabled,
            shiftModifier: CGEventFlags.maskShift.rawValue,
            digitModifiers: digitModifierRaw,
            focusKeyCode: cardFocusKeyCode,
            focusModifiers: cardFocusModifiersRaw,
            confirmKeyCode: confirmKeyCode,
            confirmModifiers: confirmModifiersRaw,
            dismissKeyCode: dismissKeyCode,
            dismissModifiers: dismissModifiersRaw,
            expandKeyCode: expandKeyCode,
            expandModifiers: expandModifiersRaw,
            collapseKeyCode: collapseKeyCode,
            collapseModifiers: collapseModifiersRaw
        )
    }

    /// Reference to the event tap for re-enabling on timeout.
    var eventTap: CFMachPort?
}

// MARK: - Global Hotkey Manager

/// Manages system-wide keyboard shortcuts via a CGEvent tap.
/// Requires Accessibility permission (System Settings → Privacy → Accessibility).
@Observable
final class GlobalHotkeyManager {
    // MARK: - Observable state

    /// True while the card modifier (⌃⌥ by default) is physically held - drives
    /// badge visibility on permission cards.
    var isCmdHeld = false

    /// True while the card-focus (jump-to-agent) modifier is physically held -
    /// drives the jump badge on the session-complete toast. Tracked separately
    /// from `isCmdHeld` because the two shortcuts are independently rebindable.
    var isCardFocusModHeld = false

    /// Default modifier for card/control shortcuts: ⌃⌥ (Control-Option).
    /// Comfortable to hold, never types special characters, and almost nothing
    /// else binds it - so Masko's global keys stop colliding with the focused
    /// app's ⌘ shortcuts. Users can re-record any combo.
    /// Card actions (accept/deny/buttons/expand/collapse) default to ⌃ alone.
    /// These only fire while a surface declares a matching command, so a single
    /// modifier can't interfere with normal typing, and ⌃ - unlike ⌥ - never
    /// types special characters and doesn't clash with the ⌥⌥ menu gesture.
    static let defaultCardModifiers: CGEventFlags = [.maskControl]
    /// Global focus toggle keeps a two-key chord: it fires from ANY app (not
    /// gated on a card), and ⌃ alone would collide with terminal Control-M
    /// (Return). Kept explicit so it doesn't inherit the lighter card default.
    static let defaultFocusToggleModifiers: CGEventFlags = [.maskControl, .maskAlternate]
    /// Default double-tap (session switcher) modifier: ⌥ - a single member of
    /// ⌃⌥, so the gesture reads as "tap Option twice".
    static let defaultDoubleTapModifier: CGEventFlags = .maskAlternate

    // MARK: - Live display labels
    // These mirror the stored shortcut bindings. They are computed once in
    // start(), because nothing rebinds a shortcut at runtime any more.

    /// Current focus-toggle label, e.g. "⌘M".
    var focusToggleLabel: String = "⌘M"
    /// Card-context "jump to running agent" label, e.g. "⌃M".
    var cardFocusLabel: String = "⌃M"
    /// Label shown on a single card-button shortcut, e.g. "⌘↩" / "⌃↩".
    var confirmLabel: String = "⌘↩"
    /// Label for the dismiss shortcut, e.g. "⌘⎋".
    var dismissLabel: String = "⌘⎋"
    /// Label for the expand-permission shortcut, e.g. "⌘P".
    var expandLabel: String = "⌘P"
    /// Label for the collapse-permission shortcut, e.g. "⌘L".
    var collapseLabel: String = "⌘L"
    /// Modifier-only prefix used for digit shortcuts, e.g. "⌘" or "⌃⌥".
    /// Combine with a digit to build the full badge ("⌘1", "⌃⌥5"…).
    var digitModifierPrefix: String = "⌘"
    /// Modifier used for the double-tap session switcher, e.g. "⌘" or "⌃".
    var doubleTapModifierLabel: String = "⌘"

    /// Currently selected button index within the topmost card (0-based via ⌘1-9). nil = none.
    var selectedButtonIndex: Int?

    /// Incremented on ⌘Enter — views observe this via .onChange to trigger the selected action.
    var confirmTrigger: Int = 0

    /// True when the CGEvent tap is active (Accessibility permission granted).
    private(set) var isActive = false

    /// Last known macOS Accessibility grant. The menu bar shows "Allow
    /// keyboard shortcuts" while this is false, the only control that asks
    /// for the grant now that there is no window. Updated on start, by the
    /// poll and by `refreshAccessibilityGrant()`; reading it costs nothing.
    private(set) var accessibilityGranted = AXIsProcessTrusted()

    // MARK: - Unified surface command callbacks

    /// Called when the focus-toggle shortcut is pressed (⌘M).
    var onToggleFocus: (() -> Void)?

    /// Called when the hide/show-mascot shortcut is pressed (⌃⌥H).
    var onToggleHideMascot: (() -> Void)?

    /// Called when double-tap Cmd opens the session switcher.
    var onSessionSwitcherOpen: (() -> Void)?

    /// Called when double-tap modifier (⌥⌥) opens the radial app menu.
    var onAppMenuOpen: (() -> Void)?

    /// One semantic route for keyboard commands owned by any rendered surface:
    /// app panels, agent cards, switchers, menus, and spaces.
    var onSurfaceCommand: ((MaskoSurfaceCommand) -> Void)?
    var onFocusedSurfaceCommand: ((_ command: MaskoSurfaceCommand, _ surfaceID: String) -> Bool)?

    // MARK: - Private

    let shared = HotkeySharedState()
    private var runLoopSource: CFRunLoopSource?
    /// Retry counter for CGEvent.tapCreate when AXIsProcessTrusted but tap fails (TCC race).
    private var tapRetryCount = 0
    private let tapMaxRetries = 3
    /// Polls AXIsProcessTrusted() every 1s while waiting for the user to grant permission.
    private var accessibilityPollTimer: Timer?
    /// Verifies the tap is still alive every 5s after successful installation.
    private var tapHealthTimer: Timer?
    private var windowFocusObservers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        windowFocusObservers = [
            center.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let panel = notification.object as? OverlayPanel else {
                    self?.shared.setLocalCommandWindow(nil)
                    return
                }
                self?.shared.setLocalCommandWindow(
                    panel.onKeyDown == nil ? nil : panel.windowNumber,
                    surfaceID: panel.resolvedCommandSurfaceID
                )
            },
            center.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let panel = notification.object as? OverlayPanel else { return }
                self?.shared.clearLocalCommandWindow(panel.windowNumber)
            }
        ]
        syncSharedShortcuts()
    }

    deinit {
        for observer in windowFocusObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Active surface command route

    private(set) var activeSurfaceCommandID: String?
    func setSurfaceCommandRoute(_ route: MaskoSurfaceCommandRoute?) {
        let previousID = activeSurfaceCommandID
        activeSurfaceCommandID = route?.surfaceID
        shared.setActiveCommandSurface(route?.surfaceID)
        if let panel = NSApp?.keyWindow as? OverlayPanel, panel.onKeyDown != nil {
            shared.setLocalCommandWindow(
                panel.windowNumber,
                surfaceID: panel.resolvedCommandSurfaceID
            )
        }
        let policy = route?.shortcutPolicy ?? []
        shared.surfaceCommandPolicyRaw = policy.rawValue
        shared.surfaceCommandIsModal = route?.shortcutScope == .modal
        if previousID != activeSurfaceCommandID, policy.contains(.activationDelay) {
            shared.cardAppearedAtMachTime = mach_absolute_time()
        } else if !policy.contains(.activationDelay) {
            shared.cardAppearedAtMachTime = 0
        }
    }

    /// Resolve host shortcuts inside a focused Masko panel. Text controls and
    /// IME composition always keep the event; only the remaining key strokes
    /// become semantic surface commands.
    @discardableResult
    @MainActor
    func handleLocalKeyDown(
        _ event: NSEvent,
        firstResponder: NSResponder?,
        surface: MaskoSurfaceDefinition? = nil
    ) -> Bool {
        guard event.type == .keyDown,
              !event.isARepeat,
              !MaskoSurfaceShortcutResolver.shouldDeferToTextInput(
                  event: event,
                  firstResponder: firstResponder
              ) else { return false }

        let activeModifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .intersection([.command, .shift, .control, .option])
        guard let command = MaskoSurfaceShortcutMapper.command(
            keyCode: Int64(event.keyCode),
            modifiers: UInt64(activeModifiers.rawValue),
            policy: surface?.shortcuts ?? MaskoSurfaceShortcutPolicy(rawValue: shared.surfaceCommandPolicyRaw),
            configuration: shared.surfaceShortcutConfiguration
        ) else { return false }
        if let surface {
            return onFocusedSurfaceCommand?(command, surface.id) ?? false
        }
        onSurfaceCommand?(command)
        return true
    }

    var activeSessionCount: Int {
        get { Int(shared.activeSessionCount) }
        set { shared.activeSessionCount = Int32(newValue) }
    }

    // MARK: - Stored shortcut bindings (read-only)
    // The settings window that recorded custom shortcuts is gone. Bindings a
    // user recorded there are still stored, so they are still honoured; the
    // rest fall back to the defaults below.

    /// Cached key code for "M" on current keyboard layout.
    /// Computed once at init to avoid calling TIS APIs from background threads
    /// (TISCopyCurrentKeyboardInputSource requires main thread).
    static let detectedKeyCodeForM: Int64 = detectKeyCodeForM()

    /// Focus-toggle shortcut. Default: auto-detected M key (46 on QWERTY,
    /// 41 on AZERTY) with ⌃⌥.
    var hotkeyKeyCode: Int64 { keyCodeDefault("hotkey_keyCode", default: Self.detectedKeyCodeForM) }
    var hotkeyModifiers: CGEventFlags {
        modifiersDefault("hotkey_modifiers", default: Self.defaultFocusToggleModifiers)
    }

    /// Hide/show-mascot shortcut. Default: ⌃⌥H (keyCode 4).
    var hideMascotKeyCode: Int64 { keyCodeDefault("hide_mascot_keyCode", default: 4) }
    var hideMascotModifiers: CGEventFlags {
        modifiersDefault("hide_mascot_modifiers", default: Self.defaultFocusToggleModifiers)
    }

    /// Master switch for card shortcuts. When off, card keystrokes pass
    /// through to the focused app.
    var cardShortcutsEnabled: Bool { boolDefault("card_shortcuts_enabled", default: true) }

    /// Modifier flags applied to the 1-9 digit shortcuts. The digit itself is
    /// semantic (button N) and never changes.
    var digitModifiers: CGEventFlags { modifiersDefault("digit_modifiers", default: Self.defaultCardModifiers) }

    /// Confirm card shortcut. Default: ⌃Return.
    var confirmKeyCode: Int64 { keyCodeDefault("confirm_keyCode", default: 36) }
    var confirmModifiers: CGEventFlags { modifiersDefault("confirm_modifiers", default: Self.defaultCardModifiers) }

    /// Card-context "jump to running agent" shortcut. Default: ⌃M.
    var cardFocusKeyCode: Int64 { keyCodeDefault("card_focus_keyCode", default: Self.detectedKeyCodeForM) }
    var cardFocusModifiers: CGEventFlags {
        modifiersDefault("card_focus_modifiers", default: Self.defaultCardModifiers)
    }

    /// Dismiss card shortcut. Default: ⌃Escape.
    var dismissKeyCode: Int64 { keyCodeDefault("dismiss_keyCode", default: 53) }
    var dismissModifiers: CGEventFlags { modifiersDefault("dismiss_modifiers", default: Self.defaultCardModifiers) }

    /// Expand permission card shortcut. Default: ⌃P.
    var expandKeyCode: Int64 { keyCodeDefault("expand_keyCode", default: 35) }
    var expandModifiers: CGEventFlags { modifiersDefault("expand_modifiers", default: Self.defaultCardModifiers) }

    /// Collapse permission card shortcut. Default: ⌃L.
    var collapseKeyCode: Int64 { keyCodeDefault("collapse_keyCode", default: 37) }
    var collapseModifiers: CGEventFlags {
        modifiersDefault("collapse_modifiers", default: Self.defaultCardModifiers)
    }

    /// Modifier used for the double-tap app menu and hold-to-show-badges.
    var doubleTapModifiers: CGEventFlags {
        modifiersDefault("double_tap_modifiers", default: Self.defaultDoubleTapModifier)
    }

    /// Copies the stored bindings into the event tap's snapshot. Runs from
    /// init, so local panel key handling and the tap agree before start().
    private func syncSharedShortcuts() {
        shared.keyCode = hotkeyKeyCode
        shared.modifiersRaw = hotkeyModifiers.rawValue
        shared.hideKeyCode = hideMascotKeyCode
        shared.hideModifiersRaw = hideMascotModifiers.rawValue
        shared.cardShortcutsEnabled = cardShortcutsEnabled
        shared.digitModifierRaw = digitModifiers.rawValue
        shared.confirmKeyCode = confirmKeyCode
        shared.confirmModifiersRaw = confirmModifiers.rawValue
        shared.dismissKeyCode = dismissKeyCode
        shared.dismissModifiersRaw = dismissModifiers.rawValue
        shared.expandKeyCode = expandKeyCode
        shared.expandModifiersRaw = expandModifiers.rawValue
        shared.collapseKeyCode = collapseKeyCode
        shared.collapseModifiersRaw = collapseModifiers.rawValue
        shared.cardFocusKeyCode = cardFocusKeyCode
        shared.cardFocusModifiersRaw = cardFocusModifiers.rawValue
        shared.doubleTapModifierRaw = doubleTapModifiers.rawValue
    }

    // MARK: - UserDefaults helpers

    private func boolDefault(_ key: String, default defaultValue: Bool) -> Bool {
        // UserDefaults.bool returns false for unset keys — check presence so
        // new installs get the intended default.
        if UserDefaults.app.object(forKey: key) == nil { return defaultValue }
        return UserDefaults.app.bool(forKey: key)
    }

    private func keyCodeDefault(_ key: String, default defaultValue: Int64) -> Int64 {
        // Presence check only: keyCode 0 is the letter A, a valid recording.
        if UserDefaults.app.object(forKey: key) == nil { return defaultValue }
        return Int64(UserDefaults.app.integer(forKey: key))
    }

    private func modifiersDefault(_ key: String, default defaultValue: CGEventFlags) -> CGEventFlags {
        if UserDefaults.app.object(forKey: key) == nil { return defaultValue }
        let raw = UserDefaults.app.integer(forKey: key)
        return raw > 0 ? CGEventFlags(rawValue: UInt64(raw)) : defaultValue
    }

    // MARK: - Labels

    /// Build a display label like "⌘⇧M" from a keycode + modifier combo.
    static func labelFor(keyCode: Int64, modifiers: CGEventFlags) -> String {
        modifierLabel(modifiers) + keyCodeToString(keyCode)
    }

    /// Build a modifier-only prefix label like "⌘⇧" or "⌃⌥". Empty string
    /// if no modifiers are set.
    static func modifierLabel(_ modifiers: CGEventFlags) -> String {
        var parts: [String] = []
        if modifiers.contains(.maskControl) { parts.append("⌃") }
        if modifiers.contains(.maskAlternate) { parts.append("⌥") }
        if modifiers.contains(.maskShift) { parts.append("⇧") }
        if modifiers.contains(.maskCommand) { parts.append("⌘") }
        return parts.joined()
    }

    /// Recompute every display label from the stored bindings.
    func refreshLabels() {
        focusToggleLabel = Self.labelFor(keyCode: hotkeyKeyCode, modifiers: hotkeyModifiers)
        confirmLabel = Self.labelFor(keyCode: confirmKeyCode, modifiers: confirmModifiers)
        dismissLabel = Self.labelFor(keyCode: dismissKeyCode, modifiers: dismissModifiers)
        expandLabel = Self.labelFor(keyCode: expandKeyCode, modifiers: expandModifiers)
        collapseLabel = Self.labelFor(keyCode: collapseKeyCode, modifiers: collapseModifiers)
        cardFocusLabel = Self.labelFor(keyCode: cardFocusKeyCode, modifiers: cardFocusModifiers)
        digitModifierPrefix = Self.modifierLabel(digitModifiers)
        doubleTapModifierLabel = Self.modifierLabel(doubleTapModifiers)
    }

    /// Detect the key code for "M" based on the current keyboard layout.
    /// Returns 46 on QWERTY, 41 on AZERTY, etc.
    private static func detectKeyCodeForM() -> Int64 {
        // Use TIS (Text Input Source) API to detect current keyboard layout
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let layoutDataRef = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            debugLog("detectKeyCodeForM: no TIS layout data, fallback to 46")
            return 46
        }
        let layoutData = unsafeBitCast(layoutDataRef, to: CFData.self) as Data
        let layoutPtr = layoutData.withUnsafeBytes { $0.bindMemory(to: UCKeyboardLayout.self).baseAddress! }

        // Try common key codes for M across layouts
        for keyCode: UInt16 in [46, 41, 40, 38] {
            var deadKeyState: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(
                layoutPtr,
                keyCode,
                UInt16(kUCKeyActionDown),
                0, // no modifiers
                UInt32(LMGetKbdType()),
                UInt32(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                4,
                &length,
                &chars
            )
            if status == noErr && length > 0 {
                let str = String(utf16CodeUnits: chars, count: length).lowercased()
                debugLog("detectKeyCodeForM: keyCode=\(keyCode) → '\(str)'")
                if str == "m" { return Int64(keyCode) }
            }
        }
        debugLog("detectKeyCodeForM: no match, falling back to 46")
        return 46
    }

    // MARK: - Lifecycle

    /// Log to a file for debugging (stdout is lost when backgrounded)
    static func debugLog(_ msg: String) {
        #if DEBUG
        // Tests must not write into the real ~/.masko-agent (found after a
        // test run left this log there before the app ever ran).
        guard NSClassFromString("XCTest") == nil else { return }
        let path = NSHomeDirectory() + "/.masko-agent/hotkey-debug.log"
        let line = "\(Date()): \(msg)\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(line.data(using: .utf8)!)
            handle.closeFile()
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
        #endif
    }

    func start() {
        accessibilityGranted = AXIsProcessTrusted()
        guard shared.eventTap == nil else { return }

        refreshLabels()

        let eventMask: CGEventMask = (
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)
        )

        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: globalHotkeyCallback,
            userInfo: refcon
        ) else {
            let trusted = AXIsProcessTrusted()
            Self.debugLog("CGEvent tap FAILED — AXIsProcessTrusted=\(trusted), retry=\(tapRetryCount)/\(tapMaxRetries)")
            print("[masko-agent] CGEvent tap failed — AXIsProcessTrusted=\(trusted), retry=\(tapRetryCount)/\(tapMaxRetries)")
            isActive = false

            if trusted {
                // TCC says yes but Mach port subsystem hasn't caught up yet.
                // Retry after a delay (up to tapMaxRetries times).
                if tapRetryCount < tapMaxRetries {
                    tapRetryCount += 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                        self?.start()
                    }
                } else {
                    print("[masko-agent] CGEvent tap failed after \(tapMaxRetries) retries — stale TCC entry?")
                }
            } else {
                // Not trusted yet. Starting hotkeys should never show the
                // macOS permission dialog by itself; only an explicit user
                // action may call requestAccessibilityPermission().
                Self.debugLog("CGEvent tap waiting for explicit Accessibility grant")
                print("[masko-agent] Global hotkey manager waiting for Accessibility permission")
                startAccessibilityPolling()
            }
            return
        }

        shared.eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isActive = true
        tapRetryCount = 0
        accessibilityPollTimer?.invalidate()
        accessibilityPollTimer = nil
        startTapHealthCheck()

        Self.debugLog("Started! shortcut=\(focusToggleLabel), keyCode=\(shared.keyCode), mods=\(shared.modifiersRaw)")
        print("[masko-agent] Global hotkey manager started (shortcut: \(focusToggleLabel))")
    }

    func stop() {
        accessibilityPollTimer?.invalidate()
        accessibilityPollTimer = nil
        tapHealthTimer?.invalidate()
        tapHealthTimer = nil
        if let tap = shared.eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        shared.eventTap = nil
        runLoopSource = nil
        isActive = false
        print("[masko-agent] Global hotkey manager stopped")
    }

    /// Reads the grant again, for when the menu bar menu opens: a grant
    /// made in System Settings after the 5 minute poll gave up still starts
    /// the shortcuts. One AXIsProcessTrusted call, sub-ms.
    func refreshAccessibilityGrant() {
        accessibilityGranted = AXIsProcessTrusted()
        if accessibilityGranted && shared.eventTap == nil {
            tapRetryCount = 0
            start()
        }
    }

    /// Prompt the macOS Accessibility permission dialog.
    /// Only for an explicit user action: the menu bar's "Allow keyboard
    /// shortcuts" row.
    func requestAccessibilityPermission() {
        tapRetryCount = 0
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        accessibilityGranted = trusted
        if trusted && shared.eventTap == nil {
            // Already trusted - delay 1s for TCC propagation, then install tap
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.start()
            }
        } else if !trusted {
            // macOS shows the AX prompt only once per app signature; after
            // a past denial the call above is silent. Open the pane
            // directly so the click always has a visible result.
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            // Not yet trusted - start polling for when user grants it
            startAccessibilityPolling()
        }
    }

    // MARK: - Accessibility polling (1s interval until granted)

    /// Polls AXIsProcessTrusted() every 1s while waiting for the user to grant
    /// accessibility in System Settings. Stops after success or 5 minutes.
    private func startAccessibilityPolling() {
        accessibilityPollTimer?.invalidate()
        let startTime = Date()
        accessibilityPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            // Timeout after 5 minutes
            if Date().timeIntervalSince(startTime) > 300 {
                print("[masko-agent] Accessibility poll timed out after 5 minutes")
                timer.invalidate()
                self.accessibilityPollTimer = nil
                return
            }
            if AXIsProcessTrusted() {
                print("[masko-agent] Accessibility granted (detected by poll)")
                self.accessibilityGranted = true
                timer.invalidate()
                self.accessibilityPollTimer = nil
                // Delay 1s for TCC propagation before installing tap
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.tapRetryCount = 0
                    self?.start()
                }
            }
        }
    }

    // MARK: - Tap health check (5s interval after installation)

    /// Verifies the CGEvent tap is still alive every 5s. macOS can disable
    /// taps silently (timeout, user input volume, system policy changes).
    private func startTapHealthCheck() {
        tapHealthTimer?.invalidate()
        tapHealthTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            guard let self, let tap = self.shared.eventTap else { return }
            if !CGEvent.tapIsEnabled(tap: tap) {
                print("[masko-agent] CGEvent tap was disabled - re-enabling")
                CGEvent.tapEnable(tap: tap, enable: true)
                // If re-enable doesn't work, reinstall
                if !CGEvent.tapIsEnabled(tap: tap) {
                    print("[masko-agent] Re-enable failed - reinstalling tap")
                    self.isActive = false
                    self.tapRetryCount = 0
                    self.start()
                }
            }
        }
    }

}

// MARK: - Mach time helper

/// Convert mach_absolute_time delta to milliseconds.
private func machTimeToMs(_ delta: UInt64) -> UInt64 {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    let nanos = delta * UInt64(info.numer) / UInt64(info.denom)
    return nanos / 1_000_000
}

// MARK: - CGEvent callback (C-compatible, runs on Mach port thread)

private func globalHotkeyCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
    let state = manager.shared

    // Handle tap being disabled by the system (timeout protection)
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        GlobalHotkeyManager.debugLog("TAP DISABLED: \(type == .tapDisabledByTimeout ? "timeout" : "userInput") — re-enabling")
        if let tap = state.eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        return Unmanaged.passUnretained(event)
    }

    let flags = event.flags
    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

    // Debug: log Cmd-related events
    if type == .flagsChanged || (type == .keyDown && flags.contains(.maskCommand)) {
        GlobalHotkeyManager.debugLog("event: type=\(type.rawValue) keyCode=\(keyCode) flags=\(flags.rawValue)")
    }

    // --- flagsChanged: track hold state of the configured modifier + double-tap ---
    if type == .flagsChanged {
        let targetMod = CGEventFlags(rawValue: state.doubleTapModifierRaw)
        let targetDown = flags.contains(targetMod)
        let wasTargetDown = state.doubleTapModHeld
        state.doubleTapModHeld = targetDown

        // Check whether any OTHER modifier is held alongside — disqualifies solitary.
        let allModMask: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]
        let otherMods = allModMask.subtracting(targetMod)
        let otherHeld = !flags.intersection(otherMods).isEmpty

        if targetDown && !wasTargetDown {
            // Target modifier just pressed — start tracking solitary press.
            state.doubleTapModSolitary = !otherHeld
        } else if targetDown && otherHeld {
            // Another modifier added while target is held — no longer solitary.
            state.doubleTapModSolitary = false
        }

        if !targetDown && wasTargetDown {
            // Target modifier just released
            if state.doubleTapModSolitary {
                let now = mach_absolute_time()
                let elapsed = state.lastDoubleTapModReleaseTime > 0
                    ? machTimeToMs(now - state.lastDoubleTapModReleaseTime)
                    : UInt64.max

                let shortcutPolicy = MaskoSurfaceShortcutPolicy(
                    rawValue: state.surfaceCommandPolicyRaw
                )
                if shortcutPolicy.contains(.confirmOnDoubleTap) {
                    // A surface may declare confirmation on the opening gesture.
                    if elapsed < 400 {
                        state.lastDoubleTapModReleaseTime = 0
                        DispatchQueue.main.async { manager.onSurfaceCommand?(.confirm) }
                    } else {
                        state.lastDoubleTapModReleaseTime = now
                    }
                } else if elapsed < 400 {
                    // Double-tap detected → open the radial app menu
                    GlobalHotkeyManager.debugLog("Double-tap modifier detected — opening app menu")
                    state.lastDoubleTapModReleaseTime = 0 // reset to prevent triple-tap
                    DispatchQueue.main.async { manager.onAppMenuOpen?() }
                } else {
                    state.lastDoubleTapModReleaseTime = now
                }
            } else {
                // Modifier was used as a compound or double-tap disabled — reset tracking
                state.lastDoubleTapModReleaseTime = 0
            }
        }

        // Badges reveal while the CARD modifier (⌃⌥) is held - not the
        // double-tap modifier - so "hold ⌃⌥ to see badges, then press a digit".
        let cardModHeld = flags.contains(CGEventFlags(rawValue: state.digitModifierRaw))
        let cardFocusModHeld = flags.contains(CGEventFlags(rawValue: state.cardFocusModifiersRaw))
        DispatchQueue.main.async {
            manager.isCmdHeld = cardModHeld
            manager.isCardFocusModHeld = cardFocusModHeld
            if !cardModHeld { manager.selectedButtonIndex = nil }
        }
        return Unmanaged.passUnretained(event)
    }

    // --- keyDown: check for our shortcuts ---
    guard type == .keyDown else { return Unmanaged.passUnretained(event) }

    // Any keyDown while the double-tap modifier is held → it's being used as
    // a compound modifier, not a solitary tap.
    if state.doubleTapModHeld {
        state.doubleTapModSolitary = false
    }

    let shortcutPolicy = MaskoSurfaceShortcutPolicy(rawValue: state.surfaceCommandPolicyRaw)

    // Check focus-toggle shortcut (configurable, default ⌘M)
    let requiredMods = CGEventFlags(rawValue: state.modifiersRaw)
    let relevantFlags: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]
    let activeFlags = flags.intersection(relevantFlags)

    if keyCode == state.keyCode && activeFlags == requiredMods {
        GlobalHotkeyManager.debugLog("⌘M MATCHED — triggering toggleFocus")
        DispatchQueue.main.async { manager.onToggleFocus?() }
        return nil // consume
    }

    // Check hide/show-mascot shortcut (configurable, default ⌃⌥H)
    if keyCode == state.hideKeyCode && activeFlags == CGEventFlags(rawValue: state.hideModifiersRaw) {
        DispatchQueue.main.async { manager.onToggleHideMascot?() }
        return nil // consume
    }

    // The modal's own focused editor gets first refusal. A visible modal owns
    // surface commands before an older key panel. This distinction requires
    // logical surface identity, not merely "some OverlayPanel is key".
    if state.localRouteOwnsActiveCommand() {
        return Unmanaged.passUnretained(event)
    }

    // A visible modal owns surface commands before an older key panel. This is
    // what prevents a previously focused app panel from closing underneath an
    // app menu, dialog, or space.
    if state.surfaceCommandIsModal,
       let command = MaskoSurfaceShortcutMapper.command(
        keyCode: keyCode,
        modifiers: activeFlags.rawValue,
        policy: shortcutPolicy,
        configuration: state.surfaceShortcutConfiguration
    ) {
        DispatchQueue.main.async { manager.onSurfaceCommand?(command) }
        return nil
    }

    // A focused panel resolves local commands in its AppKit/WebKit event path,
    // after its active text control and IME have declined them.
    if state.hasLocalCommandWindow() {
        return Unmanaged.passUnretained(event)
    }

    // Async cards wait briefly before accepting a global command so a key
    // committed to another app cannot land on a newly appeared card.
    if shortcutPolicy.contains(.activationDelay),
       state.cardAppearedAtMachTime != 0,
       machTimeToMs(mach_absolute_time() - state.cardAppearedAtMachTime) < 600 {
        return Unmanaged.passUnretained(event)
    }

    if !state.surfaceCommandIsModal,
       let command = MaskoSurfaceShortcutMapper.command(
        keyCode: keyCode,
        modifiers: activeFlags.rawValue,
        policy: shortcutPolicy,
        configuration: state.surfaceShortcutConfiguration
    ) {
        DispatchQueue.main.async { manager.onSurfaceCommand?(command) }
        return nil
    }

    return Unmanaged.passUnretained(event) // pass through
}

// MARK: - Key code → string helper

private func keyCodeToString(_ keyCode: Int64) -> String {
    // Special keys (not affected by keyboard layout)
    let specialKeys: [Int64: String] = [
        49: "␣", 50: "`", 51: "⌫", 53: "⎋", 36: "↩", 48: "⇥",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
    if let special = specialKeys[keyCode] { return special }

    // Use current keyboard layout to resolve the character
    if let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
       let layoutDataRef = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
        let layoutData = unsafeBitCast(layoutDataRef, to: CFData.self) as Data
        let layoutPtr = layoutData.withUnsafeBytes { $0.bindMemory(to: UCKeyboardLayout.self).baseAddress! }
        var deadKeyState: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(
            layoutPtr, UInt16(keyCode), UInt16(kUCKeyActionDown), 0,
            UInt32(LMGetKbdType()), UInt32(kUCKeyTranslateNoDeadKeysBit),
            &deadKeyState, 4, &length, &chars
        )
        if status == noErr && length > 0 {
            return String(utf16CodeUnits: chars, count: length).uppercased()
        }
    }
    return "Key\(keyCode)"
}
