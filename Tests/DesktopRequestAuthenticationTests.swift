import XCTest
@testable import masko

final class DesktopRequestAuthenticationTests: XCTestCase {
    func testAuthenticatedRequestIncludesDeviceAndCapabilityMetadata() throws {
        var request = URLRequest(url: try XCTUnwrap(URL(string: "https://masko.ai/test")))
        DesktopRequestAuthentication.apply(
            to: &request,
            credential: "masko_example",
            deviceId: "59e44086-3c34-4b2c-a4a2-8fca8ef7c450"
        )

        XCTAssertEqual(
            request.value(forHTTPHeaderField: "Authorization"),
            "Bearer masko_example"
        )
        XCTAssertEqual(
            request.value(forHTTPHeaderField: DesktopDeviceIdentity.requestHeader),
            "59e44086-3c34-4b2c-a4a2-8fca8ef7c450"
        )
        XCTAssertEqual(
            request.value(forHTTPHeaderField: "X-Masko-Desktop-Capabilities"),
            "desktop_authorization_v1,mascot_delivery_v1,owned_mascots_v1"
        )
    }
}
