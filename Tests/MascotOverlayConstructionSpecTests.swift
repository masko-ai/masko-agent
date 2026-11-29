import AppKit
import XCTest
@testable import masko

final class MascotOverlayConstructionSpecTests: XCTestCase {
    func testMascotPanelSpecUsesStartupPolicyAndOpacityFallback() {
        let spec = MascotOverlayConstructionSpec.mascotPanel(
            saved: MascotOverlayConstructionSpec.SavedPreferences(
                sidePixels: 150,
                savedOrigin: .zero,
                savedOpacity: 0,
                hasSavedOrigin: false
            ),
            screenFrame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )

        XCTAssertEqual(spec.mascotRect, NSRect(x: 610, y: 40, width: 150, height: 150))
        XCTAssertEqual(spec.mascotOpacity, 1)
    }

    func testMascotPanelSpecPreservesPositiveOpacity() {
        let spec = MascotOverlayConstructionSpec.mascotPanel(
            saved: MascotOverlayConstructionSpec.SavedPreferences(
                sidePixels: 150,
                savedOrigin: .zero,
                savedOpacity: 0.42,
                hasSavedOrigin: false
            ),
            screenFrame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )

        XCTAssertEqual(spec.mascotOpacity, 0.42)
    }

    func testMascotPanelContextMatchesSavedAndScreenInputs() {
        let context = MascotOverlayConstructionContext(
            saved: MascotOverlayConstructionSpec.SavedPreferences(
                sidePixels: 150,
                savedOrigin: CGPoint(x: 100, y: 120),
                savedOpacity: 0.7,
                hasSavedOrigin: true
            ),
            screenFrame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )

        XCTAssertEqual(
            MascotOverlayConstructionSpec.mascotPanel(context: context),
            MascotOverlayConstructionSpec.mascotPanel(
                saved: context.saved,
                screenFrame: context.screenFrame
            )
        )
    }

    func testStateMachineSpecBuildsMascotStatsAndPermissionRects() {
        let spec = MascotOverlayConstructionSpec.companionPanels(
            saved: MascotOverlayConstructionSpec.SavedPreferences(
                sidePixels: 200,
                savedOrigin: CGPoint(x: 100, y: 120),
                savedOpacity: 0.8,
                hasSavedOrigin: true
            ),
            screenFrame: NSRect(x: 0, y: 0, width: 800, height: 600),
            statsFittingSize: CGSize(width: 260, height: 36)
        )

        XCTAssertEqual(spec.mascotRect, NSRect(x: 100, y: 120, width: 200, height: 200))
        XCTAssertEqual(spec.mascotOpacity, 0.8)
        XCTAssertEqual(spec.statsRect, NSRect(x: 110, y: 324, width: 180, height: 36))
        XCTAssertEqual(spec.permissionRect, NSRect(x: 60, y: 364, width: 280, height: 200))
    }

    func testStateMachineSpecClampsOversizedSavedSideThroughStartupPolicy() {
        let spec = MascotOverlayConstructionSpec.companionPanels(
            saved: MascotOverlayConstructionSpec.SavedPreferences(
                sidePixels: 900,
                savedOrigin: CGPoint(x: 100, y: 120),
                savedOpacity: 1,
                hasSavedOrigin: true
            ),
            screenFrame: NSRect(x: 0, y: 0, width: 320, height: 240),
            statsFittingSize: CGSize(width: 260, height: 30)
        )

        XCTAssertEqual(spec.mascotRect, NSRect(x: 80, y: 0, width: 240, height: 240))
        XCTAssertEqual(spec.statsRect, NSRect(x: 110, y: 244, width: 180, height: 30))
        XCTAssertEqual(spec.permissionRect, NSRect(x: 60, y: 278, width: 280, height: 200))
    }

    func testStateMachineContextMatchesSavedAndScreenInputs() {
        let context = MascotOverlayConstructionContext(
            saved: MascotOverlayConstructionSpec.SavedPreferences(
                sidePixels: 200,
                savedOrigin: CGPoint(x: 100, y: 120),
                savedOpacity: 0.8,
                hasSavedOrigin: true
            ),
            screenFrame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )
        let fittingSize = CGSize(width: 260, height: 36)

        XCTAssertEqual(
            MascotOverlayConstructionSpec.companionPanels(
                context: context,
                statsFittingSize: fittingSize
            ),
            MascotOverlayConstructionSpec.companionPanels(
                saved: context.saved,
                screenFrame: context.screenFrame,
                statsFittingSize: fittingSize
            )
        )
    }
}
