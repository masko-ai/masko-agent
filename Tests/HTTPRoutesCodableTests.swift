import XCTest
@testable import masko

/// Tests for the Codable request/response types exposed via the `/v1/*`
/// HTTP API (debug + diagnostics routes). These cover decoding contracts
/// only — the actual route dispatch (bearer-token validation, 400/404
/// responses) lives in `LocalServer`/`handleHTTPAPIRouteIfMatching` and is
/// exercised by the end-to-end Claude Code smoke test, not this file.
///
/// Guards against breaking-change regressions on the wire format.
final class HTTPRoutesCodableTests: XCTestCase {
    // MARK: - Debug crash test

    func testDebugCrashTestRequestDecodesTrigger() throws {
        let json = Data(#"{"trigger":"curl_endpoint"}"#.utf8)
        let req = try JSONDecoder().decode(DebugCrashTestRequest.self, from: json)
        XCTAssertEqual(req.trigger, "curl_endpoint")
        XCTAssertEqual(try req.validatedTrigger(defaultValue: "default"), "curl_endpoint")
    }

    func testDebugCrashTestRequestUsesDefaultTriggerForBlankInput() throws {
        let req = DebugCrashTestRequest(trigger: "   ")

        XCTAssertEqual(try req.validatedTrigger(defaultValue: "local_http_endpoint"), "local_http_endpoint")
    }

    func testDebugCrashTestRequestRejectsUnsafeTrigger() {
        let req = DebugCrashTestRequest(trigger: "bad trigger; rm -rf")

        XCTAssertThrowsError(try req.validatedTrigger(defaultValue: "local_http_endpoint"))
    }

    func testDebugCrashTestResponseEncodesStatus() throws {
        let resp = DebugCrashTestResponse(status: "accepted", trigger: "curl_endpoint", crashAfterSeconds: 1)
        let data = try JSONEncoder().encode(resp)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains(#""status":"accepted""#))
        XCTAssertTrue(json.contains(#""trigger":"curl_endpoint""#))
        XCTAssertTrue(json.contains(#""crashAfterSeconds":1"#))
    }

    func testDebugDesktopStateRoundTripsAssertionFields() throws {
        var response = DebugDesktopStateResponse(
            status: "ok",
            capturedAt: Date(timeIntervalSince1970: 1_800),
            apps: [DebugDesktopAppState(appId: "codex", running: false)],
            sessions: [],
            stats: DebugDesktopStatsState(
                isVisible: false,
                sourceAppIds: [],
                activeSessionCount: 0,
                runningSessionCount: 0,
                activeSubagentCount: 0,
                compactCount: 0,
                activeInteractionCount: 0
            ),
            interactions: [],
            mascotRequests: [DebugDesktopMascotRequestState(
                id: "request-1",
                source: "focus",
                appId: "focus",
                input: "behavior::focus",
                isWinner: true
            )],
            health: [DebugDesktopHealthState(
                appId: "codex",
                status: "connected",
                phase: "succeeded",
                reason: "manual"
            )]
        )
        response.runtime = DebugDesktopRuntimeState(
            localServerLifecycle: "running",
            localServerPort: 45837,
            connectors: [DebugDesktopConnectorState(
                connectorId: "codex-hooks",
                active: false,
                ownerCount: 0
            )],
            hookRoutes: ["codex-cli": "inactive"],
            hookRoutingCounts: ["ignored_inactive": 3],
            ideStatusRefreshCompleted: true,
            ideExtensions: [DebugDesktopIDEState(
                command: "cursor",
                state: "installed",
                failureKind: nil
            )],
            ideProbeFailureCount: 0
        )

        let data = try JSONEncoder().encode(response)
        let decoded = try JSONDecoder().decode(DebugDesktopStateResponse.self, from: data)

        XCTAssertEqual(decoded, response)
    }

    func testDebugSurfaceCommandResolvesSemanticCommands() throws {
        let exit = try JSONDecoder().decode(
            DebugSurfaceCommandRequest.self,
            from: Data(#"{"command":"exit"}"#.utf8)
        )
        let selection = try JSONDecoder().decode(
            DebugSurfaceCommandRequest.self,
            from: Data(#"{"command":"select","index":2}"#.utf8)
        )
        let invalid = try JSONDecoder().decode(
            DebugSurfaceCommandRequest.self,
            from: Data(#"{"command":"escape"}"#.utf8)
        )

        XCTAssertEqual(exit.resolvedCommand, .exit)
        XCTAssertEqual(selection.resolvedCommand, .select(2))
        XCTAssertNil(invalid.resolvedCommand)
    }

    func testDebugRawInputRequiresAValidIdentifierAndTypedValue() throws {
        let boolean = try JSONDecoder().decode(
            DebugRawInputRequest.self,
            from: Data(#"{"name":"activity::isIdle","value":false}"#.utf8)
        )
        let number = try JSONDecoder().decode(
            DebugRawInputRequest.self,
            from: Data(#"{"name":"system::battery","value":42}"#.utf8)
        )
        let invalid = try JSONDecoder().decode(
            DebugRawInputRequest.self,
            from: Data(#"{"name":"not an input","value":true}"#.utf8)
        )

        XCTAssertTrue(boolean.isValid)
        XCTAssertFalse(boolean.value.boolValue)
        XCTAssertTrue(number.isValid)
        XCTAssertEqual(number.value.doubleValue, 42)
        XCTAssertFalse(invalid.isValid)
    }
}
