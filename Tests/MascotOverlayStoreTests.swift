import XCTest
@testable import masko

/// The store retains presentations and renders only the overlay selected by the
/// shared surface arbiter.
@MainActor
final class MascotOverlayStoreTests: XCTestCase {
    /// A higher-priority participant that renders elsewhere (an agent card,
    /// say) and competes for the same region.
    private let rivalID = "rival"

    private func menu() -> MascotOverlay {
        MascotOverlay(participantID: AppMenuStore.surfaceDefinition.id)
    }

    private func menuParticipation(
        priority: Double = 90,
        mode: MaskoAppSurfaceAttentionMode = .interrupt
    ) -> MaskoSurfaceParticipation {
        MaskoSurfaceParticipation(
            definition: AppMenuStore.surfaceDefinition,
            attention: MaskoSurfaceAttention(
                mode: mode,
                priority: priority
            )
        )
    }

    func testEmptyStoreHasNoHostAndNoFocus() {
        let store = MascotOverlayStore()
        XCTAssertNil(store.commandRendererID)
    }

    func testPresentedMenuOwnsHost() {
        let store = MascotOverlayStore()
        store.presentHost(menu(), participation: menuParticipation())
        resolve(store)
        XCTAssertEqual(store.commandRendererID, AppMenuStore.surfaceDefinition.id)
    }

    func testSuppressedMenuStaysPresentedAndResumes() {
        let store = MascotOverlayStore()
        store.presentHost(menu(), participation: menuParticipation(priority: 40, mode: .background))
        resolve(store, rivalPriority: 95)

        XCTAssertNil(store.commandRendererID, "the rival wins the region")
        XCTAssertTrue(store.isPresented(participantID: AppMenuStore.surfaceDefinition.id))

        resolve(store)
        XCTAssertEqual(store.commandRendererID, AppMenuStore.surfaceDefinition.id)
    }

    func testPresentHostReplacesItsArbiterDeclaration() {
        let store = MascotOverlayStore()
        store.presentHost(menu(), participation: menuParticipation(priority: 70, mode: .background))
        store.presentHost(menu(), participation: menuParticipation())
        XCTAssertEqual(store.hostSurfaceParticipations.first?.attention.priority, 90)
        XCTAssertEqual(store.hostSurfaceParticipations.first?.attention.mode, .interrupt)
    }

    func testDismissingTopClearsFocusWhenNoOtherSpace() {
        let store = MascotOverlayStore()
        store.presentHost(menu(), participation: menuParticipation())
        resolve(store)
        store.dismiss(participantID: AppMenuStore.surfaceDefinition.id)
        resolve(store)
        XCTAssertNil(store.commandRendererID)
    }

    private func resolve(_ store: MascotOverlayStore, rivalPriority: Double? = nil) {
        let frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        var participants = store.hostSurfaceParticipations.map {
            $0.participant(frame: frame)
        }
        if let rivalPriority {
            participants.append(MaskoSurfaceParticipant(
                id: rivalID,
                frame: frame,
                priority: rivalPriority,
                archetype: .space,
                mode: .exclusive
            ))
        }
        store.applySurfaceDecisions(MaskoSurfaceArbiter.resolve(participants))
    }
}
