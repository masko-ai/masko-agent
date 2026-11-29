import XCTest
@testable import masko

final class DesktopAppInstallationReceiptLedgerTests: XCTestCase {
    private var userId = ""
    private var filename = ""

    override func setUp() {
        super.setUp()
        userId = "receipt-ledger-\(UUID().uuidString)"
        filename = "receipts-\(UUID().uuidString).json"
    }

    override func tearDown() {
        let url = LocalStorage.userScopedDir(for: userId)
            .appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: url)
        super.tearDown()
    }

    private func mascotInventory(hash: String = "a") -> [DesktopInstalledMascotReport] {
        [
            DesktopInstalledMascotReport(
                resourceKind: .marketplaceListing,
                resourceId: "listing-1",
                resourceVersionNumber: 3,
                runtimeBuildId: nil,
                runtimeContentHash: String(repeating: hash, count: 64),
                isActive: true
            )
        ]
    }

    func testAcknowledgingOldSnapshotPreservesInventoryAddedLater() throws {
        let ledger = DesktopAppInstallationReceiptLedger(filename: filename)
        XCTAssertTrue(
            ledger.recordAppliedAuthorization(
                authorizationId: "authorization-1",
                mascotInventory: nil,
                userId: userId
            )
        )
        let oldReceipt = try XCTUnwrap(ledger.load(userId: userId).first)

        let inventory = mascotInventory()
        XCTAssertTrue(ledger.replaceMascotInventory(inventory, userId: userId))
        XCTAssertTrue(ledger.acknowledge(id: oldReceipt.id, userId: userId))

        let remaining = ledger.load(userId: userId)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.kind, .mascotInventory(inventory))
    }

    /// Earlier builds also queued app package inventory. A file that still
    /// holds one must keep decoding, or its pending mascot receipts are lost.
    func testFileWithLegacyAppInventoryKeepsMascotReceipts() throws {
        let legacy: [DesktopAppInstallationReceipt] = [
            DesktopAppInstallationReceipt(
                id: UUID(),
                createdAt: Date(),
                kind: .inventory([
                    DesktopInstalledAppReport(
                        appId: "example.app",
                        appVersion: "1.0.0",
                        packageHash: String(repeating: "a", count: 64)
                    )
                ])
            ),
            DesktopAppInstallationReceipt(
                id: UUID(),
                createdAt: Date(),
                kind: .authorizationCompletion("authorization-1")
            ),
        ]
        let url = LocalStorage.userScopedDir(for: userId).appendingPathComponent(filename)
        try JSONEncoder().encode(legacy).write(to: url, options: .atomic)

        let ledger = DesktopAppInstallationReceiptLedger(filename: filename)
        XCTAssertEqual(ledger.load(userId: userId).count, 2)

        XCTAssertTrue(ledger.replaceMascotInventory(mascotInventory(), userId: userId))
        let receipts = ledger.load(userId: userId)
        XCTAssertEqual(receipts.count, 3)
        XCTAssertTrue(receipts.contains { $0.kind == .authorizationCompletion("authorization-1") })
        XCTAssertTrue(receipts.contains { $0.kind == .mascotInventory(mascotInventory()) })
    }

    func testCompletionEnqueueIsIdempotent() {
        let ledger = DesktopAppInstallationReceiptLedger(filename: filename)
        XCTAssertTrue(
            ledger.recordAppliedAuthorization(
                authorizationId: "authorization-1",
                mascotInventory: nil,
                userId: userId
            )
        )
        XCTAssertTrue(
            ledger.recordAppliedAuthorization(
                authorizationId: "authorization-1",
                mascotInventory: nil,
                userId: userId
            )
        )
        XCTAssertEqual(ledger.load(userId: userId).count, 1)
    }

    func testAppliedAuthorizationPersistsCompletionAndInventoryTogether() {
        let ledger = DesktopAppInstallationReceiptLedger(filename: filename)
        let inventory = mascotInventory()

        XCTAssertTrue(
            ledger.recordAppliedAuthorization(
                authorizationId: "authorization-1",
                mascotInventory: inventory,
                userId: userId
            )
        )

        let receipts = ledger.load(userId: userId)
        XCTAssertTrue(receipts.contains { receipt in
            receipt.kind == .authorizationCompletion("authorization-1")
        })
        XCTAssertTrue(receipts.contains { receipt in
            receipt.kind == .mascotInventory(inventory)
        })
    }
}
