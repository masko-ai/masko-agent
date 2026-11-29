// SkyLightOperator.swift
// Adapted from https://github.com/Lakr233/SkyLightWindow (MIT License)
//
// Uses the private SkyLight framework to create custom Spaces at an absolute
// level above regular user Spaces. Windows delegated to one of these spaces
// do NOT participate in the Space swipe animation — they stay pinned to the
// screen like the menu bar and Dock.
//
// One SLS space is created per physical display so that windows can be
// freely dragged between monitors and re-delegated to the destination
// display's space. Without this, a window bound to a single SLS space is
// trapped on the display where that space was created, which breaks
// multi-monitor drag.

import AppKit

final class SkyLightOperator {
    static let shared = SkyLightOperator()

    private let connection: Int32
    private var spacesByDisplay: [CGDirectDisplayID: Int32] = [:]
    private var delegatedWindows: [ObjectIdentifier: DelegatedWindow] = [:]

    private final class DelegatedWindow {
        weak var window: NSWindow?
        let displayID: CGDirectDisplayID

        init(window: NSWindow, displayID: CGDirectDisplayID) {
            self.window = window
            self.displayID = displayID
        }
    }

    #if DEBUG
    private static let verboseSkyLightLogsEnabled =
        ProcessInfo.processInfo.environment["MASKO_VERBOSE_SKYLIGHT_LOGS"] == "1"
    #endif

    private typealias F_SLSMainConnectionID = @convention(c) () -> Int32
    private typealias F_SLSSpaceCreate = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias F_SLSSpaceSetAbsoluteLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias F_SLSShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias F_SLSSpaceAddWindowsAndRemoveFromSpaces = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    private let _SLSMainConnectionID: F_SLSMainConnectionID
    private let _SLSSpaceCreate: F_SLSSpaceCreate
    private let _SLSSpaceSetAbsoluteLevel: F_SLSSpaceSetAbsoluteLevel
    private let _SLSShowSpaces: F_SLSShowSpaces
    private let _SLSSpaceAddWindowsAndRemoveFromSpaces: F_SLSSpaceAddWindowsAndRemoveFromSpaces

    private init() {
        let handler = dlopen(
            "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight",
            RTLD_NOW
        )

        _SLSMainConnectionID = unsafeBitCast(
            dlsym(handler, "SLSMainConnectionID"),
            to: F_SLSMainConnectionID.self
        )
        _SLSSpaceCreate = unsafeBitCast(
            dlsym(handler, "SLSSpaceCreate"),
            to: F_SLSSpaceCreate.self
        )
        _SLSSpaceSetAbsoluteLevel = unsafeBitCast(
            dlsym(handler, "SLSSpaceSetAbsoluteLevel"),
            to: F_SLSSpaceSetAbsoluteLevel.self
        )
        _SLSShowSpaces = unsafeBitCast(
            dlsym(handler, "SLSShowSpaces"),
            to: F_SLSShowSpaces.self
        )
        _SLSSpaceAddWindowsAndRemoveFromSpaces = unsafeBitCast(
            dlsym(handler, "SLSSpaceAddWindowsAndRemoveFromSpaces"),
            to: F_SLSSpaceAddWindowsAndRemoveFromSpaces.self
        )

        connection = _SLSMainConnectionID()

        // Prune stale entries on monitor hotplug so we don't hold references
        // to SLS spaces for displays that no longer exist.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pruneDetachedDisplays() }
        }
    }

    /// Move a window into the custom system-level space for the given screen
    /// so it stays stationary during Space swipe animations on that display.
    /// If `screen` is nil, uses the window's current screen (or main as a
    /// last resort).
    func delegateWindow(_ window: NSWindow, to screen: NSScreen? = nil) {
        let targetScreen = screen ?? window.screen ?? NSScreen.main
        guard let targetScreen, let displayID = displayID(for: targetScreen) else { return }
        let windowID = ObjectIdentifier(window)
        pruneClosedWindows()
        guard delegatedWindows[windowID]?.window !== window
            || delegatedWindows[windowID]?.displayID != displayID else {
            #if DEBUG
            if Self.verboseSkyLightLogsEnabled {
                print("[SkyLight] window=\(window.windowNumber) displayID=\(displayID) already delegated")
            }
            #endif
            return
        }
        let isNewSpace = spacesByDisplay[displayID] == nil
        let space = ensureSpace(for: displayID)
        _ = _SLSSpaceAddWindowsAndRemoveFromSpaces(
            connection,
            space,
            [window.windowNumber] as CFArray,
            7
        )
        delegatedWindows[windowID] = DelegatedWindow(
            window: window,
            displayID: displayID
        )
        #if DEBUG
        if Self.verboseSkyLightLogsEnabled {
            print("[SkyLight] window=\(window.windowNumber) displayID=\(displayID) space=\(space)\(isNewSpace ? " (created)" : "") totalSpaces=\(spacesByDisplay.count)")
        }
        #endif
    }

    // MARK: - Private

    private func ensureSpace(for displayID: CGDirectDisplayID) -> Int32 {
        if let existing = spacesByDisplay[displayID] { return existing }
        let space = _SLSSpaceCreate(connection, 1, 0)
        _ = _SLSSpaceSetAbsoluteLevel(connection, space, 100)
        _ = _SLSShowSpaces(connection, [space] as CFArray)
        spacesByDisplay[displayID] = space
        return space
    }

    private func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    @MainActor
    private func pruneDetachedDisplays() {
        let currentIDs = Set(NSScreen.screens.compactMap(displayID))
        for id in spacesByDisplay.keys where !currentIDs.contains(id) {
            spacesByDisplay.removeValue(forKey: id)
        }
        delegatedWindows = delegatedWindows.filter { _, entry in
            entry.window != nil && currentIDs.contains(entry.displayID)
        }
    }

    private func pruneClosedWindows() {
        delegatedWindows = delegatedWindows.filter { $0.value.window != nil }
    }
}
