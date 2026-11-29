import AppKit
import Foundation

@MainActor
protocol OverlayObserverRegistering {
    func addObserver(
        forName name: Notification.Name,
        object: AnyObject?,
        handler: @escaping @MainActor () -> Void
    ) -> NSObjectProtocol
}

@MainActor
final class MascotOverlayObserverCoordinator {
    typealias Effect = () -> Void
    typealias ScreenProvider = () -> NSScreen?
    typealias ScreenEffect = (NSScreen) -> Void

    private static let positionSaveDebounceNanoseconds: UInt64 = 200_000_000

    private let savePosition: Effect
    private let currentScreen: ScreenProvider
    private let redelegatePanels: ScreenEffect
    private let reassertPanels: Effect
    private let scheduleHUDReposition: Effect
    private let refreshPhysicsBounds: Effect
    private let notifyPlacementChanged: Effect
    private let observerBag: OverlayObserverBag
    private let windowObservers: any OverlayObserverRegistering
    private let workspaceObservers: any OverlayObserverRegistering
    private let makePositionSaveTask: @MainActor (@escaping @MainActor () -> Void) -> Task<Void, Never>
    private var pendingPositionSave: Task<Void, Never>?

    init(
        savePosition: @escaping Effect,
        currentScreen: @escaping ScreenProvider,
        redelegatePanels: @escaping ScreenEffect,
        reassertPanels: @escaping Effect,
        scheduleHUDReposition: @escaping Effect,
        refreshPhysicsBounds: @escaping Effect = {},
        notifyPlacementChanged: @escaping Effect = {},
        observerBag: OverlayObserverBag,
        windowObservers: any OverlayObserverRegistering = NotificationCenterOverlayObserverRegistry(
            notificationCenter: .default
        ),
        workspaceObservers: any OverlayObserverRegistering = NotificationCenterOverlayObserverRegistry(
            notificationCenter: NSWorkspace.shared.notificationCenter
        ),
        makePositionSaveTask: @escaping @MainActor (@escaping @MainActor () -> Void) -> Task<Void, Never> = { save in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: positionSaveDebounceNanoseconds)
                guard !Task.isCancelled else { return }
                save()
            }
        }
    ) {
        self.savePosition = savePosition
        self.currentScreen = currentScreen
        self.redelegatePanels = redelegatePanels
        self.reassertPanels = reassertPanels
        self.scheduleHUDReposition = scheduleHUDReposition
        self.refreshPhysicsBounds = refreshPhysicsBounds
        self.notifyPlacementChanged = notifyPlacementChanged
        self.observerBag = observerBag
        self.windowObservers = windowObservers
        self.workspaceObservers = workspaceObservers
        self.makePositionSaveTask = makePositionSaveTask
    }

    deinit {
        pendingPositionSave?.cancel()
    }

    func install(for targetPanel: AnyObject, includesHUDReposition: Bool = false) {
        observerBag.add(windowObservers.addObserver(
            forName: NSWindow.didMoveNotification,
            object: targetPanel
        ) { [weak self] in
            self?.schedulePositionSave()
            if includesHUDReposition {
                self?.scheduleHUDReposition()
            }
        })

        observerBag.add(windowObservers.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: targetPanel
        ) { [weak self] in
            self?.handleScreenChanged()
        })

        observerBag.add(windowObservers.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil
        ) { [weak self] in
            self?.refreshPhysicsBounds()
            self?.notifyPlacementChanged()
        })

        // The debounced save is cancelled on teardown, so a move within the
        // debounce window would be lost on quit. Flush it synchronously.
        observerBag.add(windowObservers.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil
        ) { [weak self] in
            self?.flushPendingPositionSave()
        })

        observerBag.add(workspaceObservers.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        ) { [weak self] in
            self?.reassertPanels()
        })

        observerBag.add(workspaceObservers.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil
        ) { [weak self] in
            self?.reassertPanels()
        })
    }

    private func handleScreenChanged() {
        refreshPhysicsBounds()
        guard let screen = currentScreen() else { return }
        redelegatePanels(screen)
        notifyPlacementChanged()
    }

    private func schedulePositionSave() {
        pendingPositionSave?.cancel()
        pendingPositionSave = makePositionSaveTask { [weak self] in
            self?.pendingPositionSave = nil
            self?.savePosition()
        }
    }

    private func flushPendingPositionSave() {
        guard pendingPositionSave != nil else { return }
        pendingPositionSave?.cancel()
        pendingPositionSave = nil
        savePosition()
    }
}

@MainActor
private struct NotificationCenterOverlayObserverRegistry: OverlayObserverRegistering {
    let notificationCenter: NotificationCenter

    func addObserver(
        forName name: Notification.Name,
        object: AnyObject?,
        handler: @escaping @MainActor () -> Void
    ) -> NSObjectProtocol {
        notificationCenter.addObserver(
            forName: name,
            object: object,
            queue: .main
        ) { _ in
            Task { @MainActor in
                handler()
            }
        }
    }
}
