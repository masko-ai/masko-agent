import AppKit
import XCTest
@testable import masko

@MainActor
final class MascotOverlayObserverCoordinatorTests: XCTestCase {
    func testInstallRegistersWindowAndWorkspaceObservers() {
        let runtime = ObserverRuntimeSpy()
        let bag = OverlayObserverBag()
        let windowRegistry = ObserverRegistrySpy()
        let workspaceRegistry = ObserverRegistrySpy()
        let targetPanel = NSObject()

        let coordinator = makeCoordinator(
            runtime: runtime,
            observerBag: bag,
            windowObservers: windowRegistry,
            workspaceObservers: workspaceRegistry
        )

        coordinator.install(for: targetPanel)

        XCTAssertEqual(windowRegistry.records.map(\.name), [
            NSWindow.didMoveNotification,
            NSWindow.didChangeScreenNotification,
            NSApplication.didChangeScreenParametersNotification,
            NSApplication.willTerminateNotification
        ])
        let panelScopedNames: Set<Notification.Name> = [
            NSWindow.didMoveNotification,
            NSWindow.didChangeScreenNotification
        ]
        XCTAssertTrue(windowRegistry.records.allSatisfy { record in
            panelScopedNames.contains(record.name)
                ? record.object === targetPanel
                : record.object == nil
        })
        XCTAssertEqual(workspaceRegistry.records.map(\.name), [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didActivateApplicationNotification
        ])
        XCTAssertTrue(workspaceRegistry.records.allSatisfy { $0.object == nil })
        XCTAssertEqual(bag.count, 6)
    }

    func testObserverHandlersRouteToHostActions() async {
        let runtime = ObserverRuntimeSpy()
        runtime.currentScreen = NSScreen.main
        let bag = OverlayObserverBag()
        let windowRegistry = ObserverRegistrySpy()
        let workspaceRegistry = ObserverRegistrySpy()
        let coordinator = makeCoordinator(
            runtime: runtime,
            observerBag: bag,
            windowObservers: windowRegistry,
            workspaceObservers: workspaceRegistry
        )

        coordinator.install(for: NSObject())

        windowRegistry.fire(NSWindow.didMoveNotification)
        windowRegistry.fire(NSWindow.didChangeScreenNotification)
        workspaceRegistry.fire(NSWorkspace.activeSpaceDidChangeNotification)
        workspaceRegistry.fire(NSWorkspace.didActivateApplicationNotification)
        runtime.flushPositionSave()

        let expectedScreenEvents = NSScreen.main == nil
            ? ["reassert", "reassert", "save"]
            : ["screen", "reassert", "reassert", "save"]
        XCTAssertEqual(runtime.events, expectedScreenEvents)
    }

    func testStateMachineInstallSchedulesHUDRepositionOnPanelMove() async {
        let runtime = ObserverRuntimeSpy()
        let bag = OverlayObserverBag()
        let windowRegistry = ObserverRegistrySpy()
        let workspaceRegistry = ObserverRegistrySpy()
        let coordinator = makeCoordinator(
            runtime: runtime,
            observerBag: bag,
            windowObservers: windowRegistry,
            workspaceObservers: workspaceRegistry
        )

        coordinator.install(for: NSObject(), includesHUDReposition: true)

        windowRegistry.fire(NSWindow.didMoveNotification)

        XCTAssertEqual(runtime.events, ["hud"])
        runtime.flushPositionSave()
        XCTAssertEqual(runtime.events, ["hud", "save"])
    }

    func testPanelMoveCoalescesPositionSaves() async {
        let runtime = ObserverRuntimeSpy()
        let bag = OverlayObserverBag()
        let windowRegistry = ObserverRegistrySpy()
        let workspaceRegistry = ObserverRegistrySpy()
        let coordinator = makeCoordinator(
            runtime: runtime,
            observerBag: bag,
            windowObservers: windowRegistry,
            workspaceObservers: workspaceRegistry
        )

        coordinator.install(for: NSObject())

        windowRegistry.fire(NSWindow.didMoveNotification)
        windowRegistry.fire(NSWindow.didMoveNotification)
        windowRegistry.fire(NSWindow.didMoveNotification)

        XCTAssertEqual(runtime.events, [])
        runtime.flushPositionSave()
        XCTAssertEqual(runtime.events, ["save"])
    }

    func testScreenChangeSkipsRedelegationWhenCurrentScreenIsMissing() {
        let runtime = ObserverRuntimeSpy()
        runtime.currentScreen = nil
        let bag = OverlayObserverBag()
        let windowRegistry = ObserverRegistrySpy()
        let workspaceRegistry = ObserverRegistrySpy()
        let coordinator = makeCoordinator(
            runtime: runtime,
            observerBag: bag,
            windowObservers: windowRegistry,
            workspaceObservers: workspaceRegistry
        )

        coordinator.install(for: NSObject())

        windowRegistry.fire(NSWindow.didChangeScreenNotification)

        XCTAssertEqual(runtime.events, [])
    }

    private func makeCoordinator(
        runtime: ObserverRuntimeSpy,
        observerBag: OverlayObserverBag,
        windowObservers: any OverlayObserverRegistering,
        workspaceObservers: any OverlayObserverRegistering
    ) -> MascotOverlayObserverCoordinator {
        MascotOverlayObserverCoordinator(
            savePosition: { runtime.events.append("save") },
            currentScreen: { runtime.currentScreen },
            redelegatePanels: { _ in runtime.events.append("screen") },
            reassertPanels: { runtime.events.append("reassert") },
            scheduleHUDReposition: { runtime.events.append("hud") },
            observerBag: observerBag,
            windowObservers: windowObservers,
            workspaceObservers: workspaceObservers,
            makePositionSaveTask: { save in
                runtime.pendingPositionSave = save
                return Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            }
        )
    }
}

@MainActor
private final class ObserverRuntimeSpy {
    var events: [String] = []
    var currentScreen: NSScreen?
    var pendingPositionSave: (@MainActor () -> Void)?

    func flushPositionSave() {
        let save = pendingPositionSave
        pendingPositionSave = nil
        save?()
    }
}

@MainActor
private final class ObserverRegistrySpy: OverlayObserverRegistering {
    struct Record {
        let name: Notification.Name
        weak var object: AnyObject?
        let handler: @MainActor () -> Void
    }

    private final class Token: NSObject {}

    var records: [Record] = []

    func addObserver(
        forName name: Notification.Name,
        object: AnyObject?,
        handler: @escaping @MainActor () -> Void
    ) -> NSObjectProtocol {
        records.append(Record(name: name, object: object, handler: handler))
        return Token()
    }

    func fire(_ name: Notification.Name) {
        records
            .filter { $0.name == name }
            .forEach { $0.handler() }
    }
}
