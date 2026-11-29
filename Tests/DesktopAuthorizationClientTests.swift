import XCTest
@testable import masko

final class DesktopAuthorizationClientTests: XCTestCase {
    func testDesktopIdentityMigratesOnceFromLegacyAnalyticsIdentity() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let legacy = "59e44086-3c34-4b2c-a4a2-8fca8ef7c450"
        try legacy.write(
            to: directory.appendingPathComponent("device-id"),
            atomically: true,
            encoding: .utf8
        )

        XCTAssertEqual(
            DesktopDeviceIdentity.loadOrCreate(in: directory),
            legacy
        )

        try "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee".write(
            to: directory.appendingPathComponent("device-id"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertEqual(
            DesktopDeviceIdentity.loadOrCreate(in: directory),
            legacy,
            "analytics resets must not change the paired Desktop identity"
        )
    }

    func testDesktopIdentityFallsBackToVerifiedDefaultsWhenFileStorageFails() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let blockedDirectory = root.appendingPathComponent("not-a-directory")
        let suiteName = "DesktopDeviceIdentityTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        try Data("blocked".utf8).write(to: blockedDirectory)

        let first = DesktopDeviceIdentity.loadOrCreate(
            in: blockedDirectory,
            defaults: defaults,
            defaultsKey: "device-id"
        )
        let second = DesktopDeviceIdentity.loadOrCreate(
            in: blockedDirectory,
            defaults: defaults,
            defaultsKey: "device-id"
        )

        XCTAssertEqual(first, second)
        XCTAssertNotNil(UUID(uuidString: first))
    }

    func testSecureDeepLinkAcceptsOnlyOpaqueDesktopCode() throws {
        let valid = try XCTUnwrap(URL(string: "masko-agent://open?code=dsk_example"))
        XCTAssertEqual(
            DesktopAuthorizationDeepLink(url: valid),
            DesktopAuthorizationDeepLink(code: "dsk_example", play: false)
        )

        let compatibleMarketplaceURL = try XCTUnwrap(
            URL(
                string: "masko-agent://install/marketplace/id/listing-1?slug=fox&token=dsk_example"
            )
        )
        XCTAssertEqual(
            DesktopAuthorizationDeepLink(url: compatibleMarketplaceURL)?.code,
            "dsk_example"
        )

        let arbitraryBundle = try XCTUnwrap(
            URL(string: "masko-agent://app/install?bundle=https://example.com/app.json")
        )
        XCTAssertNil(DesktopAuthorizationDeepLink(url: arbitraryBundle))
        // Masko for Mac's schemes are not ours.
        for maskoForMac in ["masko://open?code=dsk_example", "masko-dev://open?code=dsk_example"] {
            XCTAssertNil(DesktopAuthorizationDeepLink(url: try XCTUnwrap(URL(string: maskoForMac))))
        }
        XCTAssertNil(
            DesktopAuthorizationDeepLink(
                url: try XCTUnwrap(URL(string: "masko-agent://open?code=hnd_old"))
            )
        )
        XCTAssertNil(
            DesktopAuthorizationDeepLink(
                url: try XCTUnwrap(
                    URL(string: "masko-agent://install/marketplace/fox?token=mkt_legacy")
                )
            )
        )
        XCTAssertNil(
            DesktopAuthorizationDeepLink(
                url: try XCTUnwrap(URL(string: "masko-agent://open?play=1"))
            ),
            "play alone is not a link"
        )
    }

    func testPlayIsYesOnlyForOneOrTrue() throws {
        let cases: [(String, Bool)] = [
            ("masko-agent://open?code=dsk_example&play=1", true),
            ("masko-agent://open?play=true&code=dsk_example", true),
            ("masko-agent-dev://open?code=dsk_example&play=1", true),
            ("masko-agent://install/marketplace/id/listing-1?slug=fox&token=dsk_example&play=1", true),
            ("masko-agent://open?code=dsk_example", false),
            ("masko-agent://open?code=dsk_example&play=0", false),
            ("masko-agent://open?code=dsk_example&play=false", false),
            ("masko-agent://open?code=dsk_example&play=yes", false),
            ("masko-agent://open?code=dsk_example&play=TRUE", false),
            ("masko-agent://open?code=dsk_example&play=", false),
            ("masko-agent://open?code=dsk_example&play", false),
        ]
        for (string, play) in cases {
            let link = try XCTUnwrap(DesktopAuthorizationDeepLink(url: try XCTUnwrap(URL(string: string))), string)
            XCTAssertEqual(link.code, "dsk_example", string)
            XCTAssertEqual(link.play, play, string)
        }
    }

    func testLinkedMascotDeskActionRuleTable() {
        func decide(
            play: Bool,
            overlayEnabled: Bool = true,
            active: Bool
        ) -> LinkedMascotDeskAction {
            LinkedMascotDeskAction.decide(
                play: play,
                isOverlayEnabled: overlayEnabled,
                hasActiveMascot: active
            )
        }

        // No play: today's rule, shown only when the mascot is on and
        // nothing is active. Another mascot, or the same one at its old
        // version, keeps playing.
        XCTAssertEqual(decide(play: false, active: false), .show)
        XCTAssertEqual(decide(play: false, active: true), .leave)
        XCTAssertEqual(decide(play: false, overlayEnabled: false, active: false), .leave)
        XCTAssertEqual(decide(play: false, overlayEnabled: false, active: true), .leave)

        // play=1: on the desk whatever plays now, the same mascot included
        // (it starts the new version), and the mascot turns on when off.
        XCTAssertEqual(decide(play: true, active: false), .play)
        XCTAssertEqual(decide(play: true, active: true), .play)
        XCTAssertEqual(decide(play: true, overlayEnabled: false, active: false), .play)
        XCTAssertEqual(decide(play: true, overlayEnabled: false, active: true), .play)
    }

    func testPlayTakesTheFirstLoopWhenItIsReadyInTime() async {
        let ready = await LinkedMascotDeskAction.firstLoop(within: .seconds(5)) { .cached }
        XCTAssertEqual(ready, .cached)
        let failed = await LinkedMascotDeskAction.firstLoop(within: .seconds(5)) { .failed }
        XCTAssertEqual(failed, .failed)
    }

    func testPlayStopsWaitingForASlowFirstLoop() async {
        let started = ContinuousClock.now
        let result = await LinkedMascotDeskAction.firstLoop(within: .milliseconds(50)) {
            try? await Task.sleep(for: .seconds(5))
            return .downloaded
        }
        XCTAssertNil(result)
        // The wait ends at the timeout, not when the preload does.
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2))
    }

    @MainActor
    func testALinkWaitsForStartupAndStopsWaitingAtTheTimeout() async {
        // Already started (Masko was running): no wait.
        let started = ContinuousClock.now
        let ready = await LinkedMascotDeskAction.wait(until: { true }, timeout: .seconds(5))
        XCTAssertTrue(ready)
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(50))

        // Startup resolves a few checks later.
        var checks = 0
        let resolved = await LinkedMascotDeskAction.wait(
            until: { checks += 1; return checks > 3 },
            timeout: .seconds(5),
            interval: .milliseconds(5)
        )
        XCTAssertTrue(resolved)
        XCTAssertEqual(checks, 4)

        // Startup never resolves: the wait ends at the timeout.
        let stuck = await LinkedMascotDeskAction.wait(
            until: { false },
            timeout: .milliseconds(60),
            interval: .milliseconds(10)
        )
        XCTAssertFalse(stuck)
    }

    func testAnInterruptedLinkRetriesOnceForTheSameAccountAndIsNeverDropped() {
        // Same account still signed in: redeem again once, then tell.
        XCTAssertEqual(InterruptedLinkStep.decide(attempt: 1, isSignedIn: true, sameAccount: true), .retry)
        XCTAssertEqual(InterruptedLinkStep.decide(attempt: 2, isSignedIn: true, sameAccount: true), .giveUp)
        // Signed out or another account: wait for the next sign-in, and tell.
        for attempt in [1, 2] {
            XCTAssertEqual(InterruptedLinkStep.decide(attempt: attempt, isSignedIn: false, sameAccount: false), .waitForSignIn)
            XCTAssertEqual(InterruptedLinkStep.decide(attempt: attempt, isSignedIn: true, sameAccount: false), .waitForSignIn)
        }
    }

    func testDeepLinkLogRedactsAuthorizationCode() throws {
        let url = try XCTUnwrap(
            URL(string: "masko-agent://open?code=dsk_secret&visible=yes")
        )
        let sanitized = AppDelegate.sanitizedURLForLog(url)
        XCTAssertFalse(sanitized.contains("dsk_secret"))
        XCTAssertTrue(sanitized.contains("code=%5Bredacted%5D"))
        XCTAssertTrue(sanitized.contains("visible=yes"))
    }

    /// Apps are native only, so an app link from an older web build does not
    /// decode and the person sees the could-not-apply notice.
    func testAppBundleRedemptionIsRejected() throws {
        let data = try XCTUnwrap(
            """
            {
              "authorization": {
                "id": "authorization-1",
                "resource_kind": "app_release",
                "resource_id": "release-1",
                "resource_version": "3",
                "action": "install",
                "app_id": "builder.smoke-test",
                "content_hash": "hash-1",
                "expires_at": "2026-07-14T12:05:00.000Z"
              },
              "delivery": {
                "kind": "app_bundle",
                "bundle_url": "https://storage.example.com/app.json",
                "package_hash": "hash-1"
              }
            }
            """.data(using: .utf8)
        )

        XCTAssertThrowsError(
            try JSONDecoder().decode(DesktopAuthorizationRedemption.self, from: data)
        )
    }

    func testAuthorizationRedemptionCarriesThePairedDevice() throws {
        let payload = DesktopAuthorizationRedemptionPayload(
            code: "dsk_example",
            deviceId: "11111111-2222-3333-4444-555555555555"
        )

        let data = try JSONEncoder().encode(payload)
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: String]
        )
        XCTAssertEqual(object["code"], "dsk_example")
        XCTAssertEqual(
            object["device_id"],
            "11111111-2222-3333-4444-555555555555"
        )
    }
}
