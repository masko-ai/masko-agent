import Foundation
import XCTest
@testable import masko

@MainActor
final class OverlayObserverBagTests: XCTestCase {
    func testRemoveAllDetachesNotificationCenterObserversAndClearsCount() {
        let bag = OverlayObserverBag()
        let name = Notification.Name("OverlayObserverBagTests.event")
        var callCount = 0
        let observer = NotificationCenter.default.addObserver(
            forName: name,
            object: nil,
            queue: nil
        ) { _ in
            callCount += 1
        }
        bag.add(observer)

        NotificationCenter.default.post(name: name, object: nil)
        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(bag.count, 1)

        bag.removeAll()
        NotificationCenter.default.post(name: name, object: nil)

        XCTAssertEqual(callCount, 1)
        XCTAssertEqual(bag.count, 0)
    }

    func testRemoveAllIsIdempotent() {
        let bag = OverlayObserverBag()

        bag.removeAll()
        bag.removeAll()

        XCTAssertEqual(bag.count, 0)
    }
}
