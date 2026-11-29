import XCTest
@testable import masko

@MainActor
final class AuthServiceTests: XCTestCase {
    override func tearDown() {
        UserDefaults.app.removeObject(forKey: "auth_pending_state")
        UserDefaults.app.removeObject(forKey: "auth_pending_code_verifier")
        UserDefaults.app.removeObject(forKey: "auth_pending_state_started_at")
        UserDefaults.app.removeObject(
            forKey: "debug-auth-pending-login.com.masko.agent"
        )
        UserDefaults.app.removeObject(
            forKey: "debug-auth-pending-login.com.masko.agent.dev"
        )
        super.tearDown()
    }

    func testSignInURLTargetsLocalDesktopAuthAndCarriesDevCallbackSchemeInDebug() {
        let deviceId = "11111111-2222-3333-4444-555555555555"
        let url = AuthService.shared.signInURL(deviceId: deviceId)
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = Dictionary(
            uniqueKeysWithValues: (components?.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            }
        )

        #if DEBUG
        XCTAssertEqual(components?.scheme, "http")
        XCTAssertEqual(components?.host, "localhost")
        XCTAssertEqual(components?.port, 3000)
        XCTAssertEqual(queryItems["callback_scheme"], "masko-agent-dev")
        #else
        XCTAssertEqual(components?.scheme, "https")
        XCTAssertEqual(components?.host, "masko.ai")
        XCTAssertEqual(queryItems["callback_scheme"], "masko-agent")
        #endif
        XCTAssertEqual(components?.path, "/api/auth/desktop")
        XCTAssertEqual(queryItems["device"], deviceId)
        XCTAssertNotNil(queryItems["state"])
        XCTAssertEqual(queryItems["code_challenge"]?.count, 43)
        XCTAssertNil(queryItems["token"])
        XCTAssertNil(queryItems["credential"])
        XCTAssertNil(queryItems["access_token"])
        XCTAssertNotNil(queryItems["app_version"])
        XCTAssertNotNil(queryItems["app_build"])
    }

    func testReusesPendingStateWithinTTL() {
        UserDefaults.app.removeObject(forKey: "auth_pending_state")
        UserDefaults.app.removeObject(forKey: "auth_pending_code_verifier")
        UserDefaults.app.removeObject(forKey: "auth_pending_state_started_at")

        let deviceId = "11111111-2222-3333-4444-555555555555"
        let firstURL = AuthService.shared.signInURL(deviceId: deviceId)
        let secondURL = AuthService.shared.signInURL(deviceId: deviceId)
        let firstState = queryValue(named: "state", in: firstURL)
        let secondState = queryValue(named: "state", in: secondURL)

        XCTAssertEqual(firstState, secondState)
    }

    func testGeneratesNewStateAfterTTL() {
        UserDefaults.app.set("expired-state", forKey: "auth_pending_state")
        UserDefaults.app.set(
            Date().addingTimeInterval(-(31 * 60)),
            forKey: "auth_pending_state_started_at"
        )

        let url = AuthService.shared.signInURL(
            deviceId: "11111111-2222-3333-4444-555555555555"
        )
        let state = queryValue(named: "state", in: url)

        XCTAssertNotEqual(state, "expired-state")
    }

    func testEvaluatePendingSessionRejectsStateMismatch() async {
        UserDefaults.app.set("expected-state", forKey: "auth_pending_state")
        UserDefaults.app.set(
            String(repeating: "v", count: 43),
            forKey: "auth_pending_code_verifier"
        )
        UserDefaults.app.set(Date(), forKey: "auth_pending_state_started_at")

        let url = URL(string: "masko-agent-dev://auth?code=dsa_fake&state=wrong-state")!
        let result = await AuthService.shared.evaluatePendingSession(fromCallback: url)

        XCTAssertEqual(result, .failure(.stateMismatch))
    }

    private func queryValue(named name: String, in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == name })?
            .value
    }
}
