import Foundation
import XCTest
@testable import masko

final class TrafficCaptureTests: XCTestCase {
    func testMaintenanceSecuresRetainedSegmentsAndRemovesExpiredFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-traffic-maintenance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let current = directory.appendingPathComponent("traffic-20260713.jsonl")
        let rotated = directory.appendingPathComponent("traffic-20260713.jsonl.1")
        let expired = directory.appendingPathComponent("traffic-20260701.jsonl")
        let unrelated = directory.appendingPathComponent("other.log")

        for file in [current, rotated, expired, unrelated] {
            try Data("{}\n".utf8).write(to: file)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o644, .modificationDate: now],
                ofItemAtPath: file.path
            )
        }
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-3 * 86_400)],
            ofItemAtPath: expired.path
        )

        DiagnosticFile.prune(in: directory, prefix: "traffic-", retentionDays: 2, now: now)

        XCTAssertTrue(FileManager.default.fileExists(atPath: current.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: rotated.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: expired.path))
        XCTAssertEqual(try permissions(of: current), 0o600)
        XCTAssertEqual(try permissions(of: rotated), 0o600)
        XCTAssertEqual(try permissions(of: unrelated), 0o644)
    }

    private func permissions(of file: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
    }
}
