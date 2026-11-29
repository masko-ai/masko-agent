import Foundation
import XCTest
@testable import masko

final class VideoCacheSignedURLTests: XCTestCase {
    func testGCSExpiredTokenResponseRequiresCredentialRefresh() {
        let body = Data(
            """
            <?xml version='1.0' encoding='UTF-8'?>
            <Error><Code>ExpiredToken</Code><Message>Invalid argument.</Message></Error>
            """.utf8
        )

        XCTAssertTrue(VideoCache.isExpiredCredentialResponse(statusCode: 400, body: body))
        XCTAssertTrue(VideoCache.isExpiredCredentialResponse(statusCode: 403, body: nil))
    }

    func testOtherBadRequestDoesNotMasqueradeAsExpiredCredentials() {
        let body = Data(
            """
            <?xml version='1.0' encoding='UTF-8'?>
            <Error><Code>InvalidArgument</Code><Message>Invalid argument.</Message></Error>
            """.utf8
        )

        XCTAssertFalse(VideoCache.isExpiredCredentialResponse(statusCode: 400, body: body))
        XCTAssertFalse(VideoCache.isExpiredCredentialResponse(statusCode: 500, body: nil))
    }
}
