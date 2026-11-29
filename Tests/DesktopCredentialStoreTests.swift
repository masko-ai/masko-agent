import XCTest
@testable import masko

final class DesktopCredentialStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""
    private var bundleIdentifier = ""

    override func setUp() {
        super.setUp()
        suiteName = "DesktopCredentialStoreTests.\(UUID().uuidString)"
        bundleIdentifier = "com.masko.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testActiveAndPendingCredentialsAreVerifiedAndRemovable() {
        let store = DesktopCredentialStore(
            bundleIdentifier: bundleIdentifier,
            defaults: defaults
        )

        XCTAssertTrue(store.writeActiveCredential("masko_active"))
        XCTAssertEqual(store.readActiveCredential(), "masko_active")
        XCTAssertTrue(store.writePendingLoginCredential("masko_pending"))
        XCTAssertEqual(store.readPendingLoginCredential(), "masko_pending")
        XCTAssertTrue(store.deletePendingLoginCredential())
        XCTAssertNil(store.readPendingLoginCredential())
        XCTAssertTrue(store.deleteActiveCredential())
        XCTAssertNil(store.readActiveCredential())
    }

    func testRevocationLedgerRoundTripsLegacyTokenKey() throws {
        let store = DesktopCredentialStore(
            bundleIdentifier: bundleIdentifier,
            defaults: defaults
        )
        let pending = [
            PendingDesktopCredentialRevocation(
                credential: "masko_old",
                deviceId: "59e44086-3c34-4b2c-a4a2-8fca8ef7c450",
                notBefore: Date(timeIntervalSince1970: 123)
            )
        ]

        XCTAssertTrue(store.saveRevocations(pending))
        XCTAssertEqual(store.loadRevocations(), pending)

        let key = "debug-auth-pending-revocations.\(bundleIdentifier)"
        let encoded = try XCTUnwrap(defaults.string(forKey: key))
        XCTAssertTrue(encoded.contains("\"token\""))
        XCTAssertFalse(encoded.contains("\"credential\""))
    }
}
