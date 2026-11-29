import AppKit
import XCTest
@testable import masko

final class MaskoSurfaceArbiterTests: XCTestCase {
    private let frame = NSRect(x: 0, y: 0, width: 100, height: 100)

    func testInterruptPreemptsExclusiveRegardlessOfPriority() throws {
        let decisions = MaskoSurfaceArbiter.resolve([
            participant("exclusive", priority: 100, mode: .exclusive),
            participant("interrupt", priority: 1, mode: .interrupt),
        ])

        XCTAssertTrue(try decision("interrupt", in: decisions).isVisible)
        XCTAssertFalse(try decision("exclusive", in: decisions).isVisible)
    }

    func testPriorityBreaksTieWithinAttentionMode() throws {
        let decisions = MaskoSurfaceArbiter.resolve([
            participant("low", priority: 20, mode: .exclusive),
            participant("high", priority: 80, mode: .exclusive),
        ])

        XCTAssertTrue(try decision("high", in: decisions).isVisible)
        XCTAssertFalse(try decision("low", in: decisions).isVisible)
    }

    func testEqualRankExclusiveSurfacesUseDeterministicOrder() throws {
        let decisions = MaskoSurfaceArbiter.resolve([
            participant("first", priority: 50, archetype: .panel, mode: .exclusive),
            participant("second", priority: 50, archetype: .notice, mode: .exclusive),
        ])

        XCTAssertTrue(try decision("first", in: decisions).isVisible)
        XCTAssertFalse(try decision("second", in: decisions).isVisible)
    }

    func testEqualRankExclusiveSpacesSelectTheMostRecent() throws {
        let decisions = MaskoSurfaceArbiter.resolve([
            participant(
                "older",
                priority: 50,
                archetype: .space,
                mode: .exclusive,
                updatedAt: Date(timeIntervalSince1970: 1)
            ),
            participant(
                "newer",
                priority: 50,
                archetype: .space,
                mode: .exclusive,
                updatedAt: Date(timeIntervalSince1970: 2)
            ),
        ])

        XCTAssertFalse(try decision("older", in: decisions).isVisible)
        XCTAssertTrue(try decision("newer", in: decisions).isVisible)
    }

    func testOneMultiplicitySelectsLatestInstanceOfSameDeclaration() throws {
        let decisions = MaskoSurfaceArbiter.resolve([
            participant("older", priority: 50, mode: .exclusive, multiplicityKey: "app:game", updatedAt: Date(timeIntervalSince1970: 1)),
            participant("newer", priority: 50, mode: .exclusive, multiplicityKey: "app:game", updatedAt: Date(timeIntervalSince1970: 2)),
        ])

        XCTAssertFalse(try decision("older", in: decisions).isVisible)
        XCTAssertTrue(try decision("newer", in: decisions).isVisible)
        XCTAssertEqual(try decision("older", in: decisions).visibilityReason, "multiplicity-capacity")
    }

    func testEqualRankBackgroundSurfacesMayCompose() throws {
        let decisions = MaskoSurfaceArbiter.resolve([
            participant("panel", priority: 50, archetype: .panel, mode: .background),
            participant("space", priority: 50, archetype: .space, mode: .background),
        ])

        XCTAssertTrue(try decision("panel", in: decisions).isVisible)
        XCTAssertTrue(try decision("space", in: decisions).isVisible)
    }

    func testPhysicalOrderUsesPresetLayerInsteadOfAttentionRank() {
        let panel = participant(
            "panel",
            priority: 100,
            archetype: .panel,
            mode: .interrupt
        )
        let space = participant(
            "space",
            priority: 1,
            archetype: .space,
            mode: .background
        )

        XCTAssertTrue(MaskoSurfaceArbiter.rendersBehind(panel, space))
        XCTAssertFalse(MaskoSurfaceArbiter.rendersBehind(space, panel))
    }

    private func participant(
        _ id: String,
        priority: Double,
        archetype: MaskoSurfaceArchetype = .panel,
        mode: MaskoAppSurfaceAttentionMode,
        multiplicityKey: String? = nil,
        updatedAt: Date = .distantPast
    ) -> MaskoSurfaceParticipant {
        MaskoSurfaceParticipant(
            id: id,
            frame: frame,
            priority: priority,
            archetype: archetype,
            mode: mode,
            multiplicityKey: multiplicityKey,
            cardinality: .one,
            updatedAt: updatedAt
        )
    }

    private func decision(
        _ id: String,
        in decisions: [MaskoSurfaceParticipantDecision]
    ) throws -> MaskoSurfaceParticipantDecision {
        try XCTUnwrap(decisions.first { $0.participant.id == id })
    }
}
