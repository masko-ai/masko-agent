import XCTest
@testable import masko

final class ConstantsServerPortTests: XCTestCase {
    private let defaults = UserDefaults.app
    private let serverPortKey = "serverPort"

    override func tearDown() {
        super.tearDown()
        defaults.removeObject(forKey: serverPortKey)
    }

    func testServerPortUsesSafeDefaultWhenUnset() {
        defaults.removeObject(forKey: serverPortKey)

        XCTAssertEqual(Constants.serverPort, Constants.defaultServerPort)
    }

    func testDefaultPortRangeStaysClearOfMaskoForMac() {
        // Masko for Mac listens on 45832 and up to nine ports above it.
        let maskoForMacRange: Range<UInt16> = 45832..<45842
        let ours = Constants.defaultServerPort..<(Constants.defaultServerPort + 10)
        XCTAssertEqual(Constants.defaultServerPort, 46832)
        XCTAssertFalse(ours.overlaps(maskoForMacRange))
    }

    func testServerPortPreservesCustomStoredValue() {
        defaults.set(47001, forKey: serverPortKey)

        XCTAssertEqual(Constants.serverPort, 47001)
    }
}
