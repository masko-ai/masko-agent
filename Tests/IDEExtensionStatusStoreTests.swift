import XCTest
@testable import masko

@MainActor
final class IDEExtensionStatusStoreTests: XCTestCase {
    func testRuntimeGatePreservesExistingValueWhenAProbeFails() {
        let failure = ExtensionInstaller.IDEStatus.ProbeFailure(
            kind: .timedOut,
            message: "Probe timed out."
        )
        let statuses = [ExtensionInstaller.IDEStatus(
            name: "Cursor",
            command: "cursor",
            state: .probeFailed(failure)
        )]

        XCTAssertNil(IDEExtensionStatusStore.runtimeGateValue(for: statuses))
        XCTAssertFalse(failure.kind.isOperationalError)
    }

    func testRuntimeGateReflectsKnownInstalledAndNotInstalledStates() {
        let installed = ExtensionInstaller.IDEStatus(
            name: "Cursor",
            command: "cursor",
            state: .installed
        )
        let notInstalled = ExtensionInstaller.IDEStatus(
            name: "VS Code",
            command: "code",
            state: .notInstalled
        )

        XCTAssertEqual(IDEExtensionStatusStore.runtimeGateValue(for: [installed]), true)
        XCTAssertEqual(IDEExtensionStatusStore.runtimeGateValue(for: [notInstalled]), false)
        XCTAssertNil(IDEExtensionStatusStore.runtimeGateValue(for: []))
    }
}
