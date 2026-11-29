import Foundation
import XCTest
@testable import masko

final class SafeProcessRunnerTests: XCTestCase {
    func testRunCapturesOutput() throws {
        let result = try SafeProcessRunner.run(
            executablePath: "/bin/echo",
            arguments: ["masko-ok"],
            timeout: 1
        )

        XCTAssertEqual(result.terminationStatus, 0)
        XCTAssertTrue(result.stdout.contains("masko-ok"))
    }

    func testRunTimesOutHungCommand() {
        let start = Date()

        XCTAssertThrowsError(
            try SafeProcessRunner.run(
                executablePath: "/bin/sleep",
                arguments: ["5"],
                timeout: 0.05
            )
        ) { error in
            guard case SafeProcessRunner.Failure.timedOut = error else {
                return XCTFail("Expected timeout, got \(error)")
            }
        }

        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }
}
