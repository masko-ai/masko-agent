import XCTest
@testable import masko

/// Regression guard for MAS-143: Antigravity SIGABRT crash loop caused by
/// the IDE-status read path probing every CLI in `vscodeConfigs`, including
/// IDEs flagged `skipAutoInstall=true`. Probing Antigravity's CLI shells out
/// `antigravity --list-extensions`, which crashes its extension host during
/// module resolution.
///
/// Contract pinned by these tests:
///   1. `allIDEStatuses()` never returns a status for an IDE flagged
///      `skipAutoInstall=true`. This holds regardless of whether the CLI is
///      on PATH, because the filter happens before `resolveCommand` runs.
///   2. The bundle-id lookup table still recognizes the skipped IDE. The
///      entry stays in `vscodeConfigs` so `uriScheme(forBundleId:)` and the
///      `IDETerminalFocus` exclusion list keep working; only the
///      probe-at-status-time path is skipped.
final class ExtensionInstallerSkipAutoInstallTests: XCTestCase {

    /// Antigravity must never appear in `allIDEStatuses()`. The current
    /// `vscodeConfigs` table marks it `skipAutoInstall=true` precisely so
    /// the read path skips it.
    ///
    /// The probe is replaced so the test runs no IDE's command-line tool
    /// (they took 1.3 s) and can check that Antigravity's is never probed.
    func testAllIDEStatusesExcludesAntigravity() {
        var probed: [String] = []
        let statuses = ExtensionInstaller.allIDEStatuses { ide in
            probed.append(ide.command)
            return .notInstalled
        }
        XCTAssertFalse(probed.contains("antigravity"), "Antigravity's CLI must never be probed")
        XCTAssertTrue(probed.contains("code"), "the other IDEs are still probed")
        XCTAssertFalse(
            statuses.contains(where: { $0.command == "antigravity" }),
            "allIDEStatuses() must not surface antigravity. Probing its CLI " +
            "(`antigravity --list-extensions`) crashes the extension host " +
            "with SIGABRT during module resolution. See MAS-143."
        )
    }

    /// Antigravity must remain in the bundle-id lookup table even though
    /// it's filtered from the status list. Removing it would break URI
    /// scheme resolution for any future Antigravity-aware code path.
    func testAntigravityBundleIdStillResolvesURIScheme() {
        let scheme = ExtensionInstaller.uriScheme(forBundleId: "com.google.antigravity")
        XCTAssertEqual(
            scheme,
            "antigravity",
            "Antigravity entry must stay in vscodeConfigs so uriScheme(forBundleId:) " +
            "still resolves it. The fix only suppresses the CLI probe, not the entry."
        )
    }
}
