import AppKit
import Foundation

@MainActor
final class AppStoreLifecycleCoordinator {
    private let authNotificationCenter: NotificationCenter
    private let workspaceNotificationCenter: NotificationCenter
    private let appNotificationCenter: NotificationCenter
    private let now: () -> Date
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var lastForegroundReconcileDate: Date = .distantPast

    init(
        authNotificationCenter: NotificationCenter = .default,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        appNotificationCenter: NotificationCenter = .default,
        now: @escaping () -> Date = Date.init
    ) {
        self.authNotificationCenter = authNotificationCenter
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.appNotificationCenter = appNotificationCenter
        self.now = now
    }

    func installForegroundReconcileObserver(
        reconcileSessions: @escaping @MainActor () -> Void,
        isHotkeyActive: @escaping @MainActor () -> Bool,
        canStartHotkey: @escaping @MainActor () -> Bool,
        startHotkey: @escaping @MainActor () -> Void
    ) {
        observers.append((
            workspaceNotificationCenter,
            workspaceNotificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.handleForegroundActivation(
                        reconcileSessions: reconcileSessions,
                        isHotkeyActive: isHotkeyActive,
                        canStartHotkey: canStartHotkey,
                        startHotkey: startHotkey
                    )
                }
            }
        ))
    }

    func installTerminationObserver(stopApp: @escaping @MainActor () -> Void) {
        observers.append((
            appNotificationCenter,
            appNotificationCenter.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in stopApp() }
            }
        ))
    }

    func stop() {
        for (center, token) in observers {
            center.removeObserver(token)
        }
        observers.removeAll()
    }

    private func handleForegroundActivation(
        reconcileSessions: @escaping @MainActor () -> Void,
        isHotkeyActive: @escaping @MainActor () -> Bool,
        canStartHotkey: @escaping @MainActor () -> Bool,
        startHotkey: @escaping @MainActor () -> Void
    ) {
        let currentDate = now()
        if currentDate.timeIntervalSince(lastForegroundReconcileDate) >= 30 {
            lastForegroundReconcileDate = currentDate
            reconcileSessions()
        }
        if canStartHotkey() && !isHotkeyActive() {
            startHotkey()
        }
    }
}
