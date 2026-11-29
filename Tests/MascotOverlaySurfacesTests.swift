import Foundation
import Testing
@testable import masko

@Suite("MascotOverlaySurfaces")
@MainActor
struct MascotOverlaySurfacesTests {
    @Test("runtime and placement overlay surfaces are independent callback ports")
    func runtimeAndPlacementSurfacesAreIndependent() {
        let runtime = RuntimeSurfaceSpy()
        let placement = PlacementSurfaceSpy()

        let callbacks = AppStoreRuntimeCallbacks(
            mascotRuntimeSurface: { runtime },
            mascotPlacementSurface: { placement }
        )

        callbacks.mascotRuntimeSurface()?.setMascotInput(
            name: "behavior::working",
            value: .bool(true),
            loopExitMode: .afterLoop,
            routingPolicy: .settledPath,
            payload: nil,
            options: MascotOverlayInputOptions()
        )
        callbacks.mascotRuntimeSurface()?.refreshMascotInputSnapshot()
        callbacks.mascotPlacementSurface()?.placeMascot(.topRight, animated: false)

        #expect(runtime.inputs == ["behavior::working"])
        #expect(runtime.refreshCount == 1)
        #expect(placement.placements.count == 1)
        #expect(placement.placements.first?.preference == .topRight)
        #expect(placement.placements.first?.animated == false)
    }
}

@MainActor
private final class RuntimeSurfaceSpy: MascotOverlayRuntimeSurface {
    private(set) var inputs: [String] = []
    private(set) var refreshCount = 0

    func handleEventTrigger(_ trigger: MascotRuntimeEventTrigger) {}

    func setMascotInput(
        name: String,
        value: ConditionValue,
        loopExitMode: MascotBehaviorLoopExitMode,
        routingPolicy: MascotRoutingPolicy?,
        payload: MascotBehaviorPayload?,
        options: MascotOverlayInputOptions
    ) {
        inputs.append(name)
    }

    func refreshMascotInputSnapshot() {
        refreshCount += 1
    }

    func supportsMascotInput(_ name: String) -> Bool {
        true
    }
}

@MainActor
private final class PlacementSurfaceSpy: MascotOverlayPlacementSurface {
    private(set) var placements: [(preference: MascotPlacementPreference, animated: Bool)] = []

    func placeMascot(_ preference: MascotPlacementPreference, animated: Bool) {
        placements.append((preference, animated))
    }
}
