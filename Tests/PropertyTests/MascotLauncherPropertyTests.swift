import Foundation
import XCTest
@testable import masko

/// The launch rule, on the player launch fixture of
/// `MascotLauncherPlayerTests`.
extension MascotLauncherPlayerTests {
    // MASCOT-04 (masko-desktop launch history): a mascot being prepared was shown although the overlay was switched off meanwhile.
    func testALaunchCommitsOnlyWhenTheOverlayIsStillEnabledAfterPreparing() async {
        await forAllAsync(runs: 24, generate: { g in
            (enabledAtStart: g.bool(0.8), enabledAfterPrepare: g.bool(), release: "rel-\(g.int(1...3))", duration: Double(g.int(1...4)))
        }) { input in
            let fixture = self.makeFixture(isEnabled: input.enabledAtStart)
            fixture.onDeliver = { fixture.surface.isEnabled = input.enabledAfterPrepare }
            fixture.launcher.launchPersistent(try self.config(release: input.release, duration: input.duration))
            for _ in 0..<20 {
                if fixture.events.contains("commit:player") || fixture.events.contains("deliver:Walker") && !input.enabledAfterPrepare { break }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
            let committed = fixture.events.contains("commit:player")
            try expectEqual(committed, input.enabledAtStart && input.enabledAfterPrepare, "commit after \(fixture.events)")
            if !input.enabledAtStart { try expect(fixture.events.isEmpty, "a disabled overlay prepared a launch") }
        }
    }
}
