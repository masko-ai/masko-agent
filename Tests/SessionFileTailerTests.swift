import Foundation
import XCTest
@testable import masko

/// Tests for ``SessionFileTailer`` - the byte-offset JSONL tailer shared by the
/// Claude and Codex session monitors.
///
/// The headline guard here is the multi-byte UTF-8 chunk-boundary case: a poll
/// that lands mid-write (between the bytes of an emoji/smart-quote/unicode
/// character) must NOT decode-and-drop the unfinished bytes, because losing the
/// line that closes a turn is exactly what pins the mascot "working" forever.
final class SessionFileTailerTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SessionFileTailerTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        dir = nil
        super.tearDown()
    }

    // MARK: - Helpers

    /// A tailer over a single file. `pollOnce()` runs the scan a periodic
    /// reconciliation runs, so reads are deterministic.
    private func makeTailer(for file: URL, onLine: @escaping (String) -> Void) -> PolledTailer {
        let tailer = PolledTailer(file: file) { line, _ in onLine(line) }
        tailer.pollOnce()
        return tailer
    }

    private func write(_ data: Data, to file: URL) {
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        let handle = try! FileHandle(forWritingTo: file)
        handle.seekToEndOfFile()
        handle.write(data)
        handle.closeFile()
    }

    private func append(_ string: String, to file: URL) {
        write(Data(string.utf8), to: file)
    }

    // MARK: - Tests

    func testAppendedCompleteLinesAreDelivered() {
        let file = dir.appendingPathComponent("s.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        var lines: [String] = []
        let tailer = makeTailer(for: file) { lines.append($0) }
        defer { tailer.stop() }

        append("{\"a\":1}\n{\"b\":2}\n", to: file)
        tailer.pollOnce()

        XCTAssertEqual(lines, ["{\"a\":1}", "{\"b\":2}"])
    }

    func testIncompleteTrailingLineIsHeldUntilNewlineArrives() {
        let file = dir.appendingPathComponent("s.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        var lines: [String] = []
        let tailer = makeTailer(for: file) { lines.append($0) }
        defer { tailer.stop() }

        append("{\"a\":1}\n{\"b\":2", to: file)   // second line has no newline yet
        tailer.pollOnce()
        XCTAssertEqual(lines, ["{\"a\":1}"], "a half-written line must not be delivered")

        append("}\n", to: file)                   // complete it
        tailer.pollOnce()
        XCTAssertEqual(lines, ["{\"a\":1}", "{\"b\":2}"], "the completed line is delivered intact")
    }

    /// Regression guard for the data-loss bug: a chunk that ends in the middle
    /// of a multi-byte UTF-8 sequence must be re-read, not decoded-and-dropped.
    func testChunkEndingMidMultiByteUTF8IsNotDropped() {
        let file = dir.appendingPathComponent("s.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        var lines: [String] = []
        let tailer = makeTailer(for: file) { lines.append($0) }
        defer { tailer.stop() }

        // "🎉" is the 4 bytes F0 9F 8E 89. Split the write inside it so the
        // first poll sees a chunk ending mid-character (and with no newline).
        var part1 = Data("{\"v\":\"".utf8)
        part1.append(contentsOf: [0xF0, 0x9F])
        write(part1, to: file)
        tailer.pollOnce()
        XCTAssertEqual(lines, [], "a chunk torn mid multi-byte char delivers nothing yet")

        var part2 = Data([0x8E, 0x89])
        part2.append(Data("\"}\n".utf8))
        write(part2, to: file)
        tailer.pollOnce()
        XCTAssertEqual(lines, ["{\"v\":\"🎉\"}"], "the emoji line is reassembled and delivered intact")
    }

    func testTruncationResetsOffsetAndRereadsFromTop() {
        let file = dir.appendingPathComponent("s.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        var lines: [String] = []
        let tailer = makeTailer(for: file) { lines.append($0) }
        defer { tailer.stop() }

        append("{\"old\":1}\n{\"old\":2}\n", to: file)
        tailer.pollOnce()
        XCTAssertEqual(lines, ["{\"old\":1}", "{\"old\":2}"])

        // Rotation in place: shrink the file, then write fresh content.
        try! Data().write(to: file)               // truncate to empty (size < offset)
        append("{\"new\":1}\n", to: file)
        tailer.pollOnce()

        XCTAssertEqual(
            lines,
            ["{\"old\":1}", "{\"old\":2}", "{\"new\":1}"],
            "after truncation the offset resets to 0 and fresh content is re-read without mis-seeking"
        )
    }

    func testTruncationIsDetectedWhenRewriteGrowsPastOldOffset() {
        let file = dir.appendingPathComponent("rewrite.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        var lines: [String] = []
        let tailer = SessionFileTailer { line, _ in lines.append(line) }
        defer { tailer.stop() }
        tailer.register(file, offset: .beginning)
        append("{\"old\":1}\n", to: file)
        tailer.processChangedFiles([file])

        try! Data("{\"replacement\":\"longer than the original record\"}\n".utf8).write(to: file)
        tailer.processChangedFiles([file])

        XCTAssertEqual(lines, [
            "{\"old\":1}",
            "{\"replacement\":\"longer than the original record\"}"
        ])
    }

    func testExplicitRegistrationAtBeginningReadsExistingContent() {
        let file = dir.appendingPathComponent("beginning.jsonl")
        try! Data("{\"existing\":true}\n".utf8).write(to: file)
        var lines: [String] = []
        let tailer = SessionFileTailer { line, _ in lines.append(line) }
        defer { tailer.stop() }

        tailer.register(file, offset: .beginning)
        tailer.processChangedFiles([file])

        XCTAssertEqual(lines, ["{\"existing\":true}"])
    }

    func testExplicitRegistrationAtEndIgnoresExistingContent() {
        let file = dir.appendingPathComponent("end.jsonl")
        try! Data("{\"existing\":true}\n".utf8).write(to: file)
        var lines: [String] = []
        let tailer = SessionFileTailer { line, _ in lines.append(line) }
        defer { tailer.stop() }

        tailer.register(file, offset: .end)
        tailer.processChangedFiles([file])
        append("{\"new\":true}\n", to: file)
        tailer.processChangedFiles([file])

        XCTAssertEqual(lines, ["{\"new\":true}"])
    }

    func testTailSnapshotReportsIncompleteFinalRecord() throws {
        let file = dir.appendingPathComponent("partial-snapshot.jsonl")
        try Data("{\"old\":true}\n{\"new\":".utf8).write(to: file)

        let snapshot = SessionFileTailer.readTailSnapshot(of: file, maxBytes: 1_024)

        XCTAssertEqual(snapshot.lines, ["{\"old\":true}"])
        XCTAssertTrue(snapshot.hasIncompleteFinalRecord)
        XCTAssertEqual(snapshot.resumeOffset, UInt64(Data("{\"old\":true}\n".utf8).count))
    }

    func testTailSnapshotReportsCompleteFinalRecord() throws {
        let file = dir.appendingPathComponent("complete-snapshot.jsonl")
        try Data("{\"old\":true}\n{\"new\":true}\n".utf8).write(to: file)

        let snapshot = SessionFileTailer.readTailSnapshot(of: file, maxBytes: 1_024)

        XCTAssertEqual(snapshot.lines, ["{\"old\":true}", "{\"new\":true}"])
        XCTAssertFalse(snapshot.hasIncompleteFinalRecord)
        XCTAssertEqual(snapshot.resumeOffset, UInt64(Data("{\"old\":true}\n{\"new\":true}\n".utf8).count))
    }

    func testProcessingOneChangedFileDoesNotReadAnotherTrackedFile() {
        let first = dir.appendingPathComponent("first.jsonl")
        let second = dir.appendingPathComponent("second.jsonl")
        FileManager.default.createFile(atPath: first.path, contents: nil)
        FileManager.default.createFile(atPath: second.path, contents: nil)
        var deliveredPaths: [String] = []
        let tailer = SessionFileTailer { _, file in deliveredPaths.append(file.lastPathComponent) }
        defer { tailer.stop() }
        tailer.register(first, offset: .end)
        tailer.register(second, offset: .end)
        append("{\"first\":1}\n", to: first)
        append("{\"second\":1}\n", to: second)

        tailer.processChangedFiles([first])

        XCTAssertEqual(deliveredPaths, ["first.jsonl"])
    }

    func testReconciliationRemovesVanishedPaths() {
        let first = dir.appendingPathComponent("first.jsonl")
        let second = dir.appendingPathComponent("second.jsonl")
        FileManager.default.createFile(atPath: first.path, contents: nil)
        FileManager.default.createFile(atPath: second.path, contents: nil)
        let tailer = SessionFileTailer()
        defer { tailer.stop() }
        tailer.register(first, offset: .end)
        tailer.register(second, offset: .end)

        tailer.reconcile(currentFiles: [first]) { _ in .end }

        XCTAssertTrue(tailer.isTracking(first))
        XCTAssertFalse(tailer.isTracking(second))
    }

    func testSamePathReplacementUsesBeginningPolicy() {
        let file = dir.appendingPathComponent("replace.jsonl")
        try! Data("{\"old\":1}\n".utf8).write(to: file)
        var lines: [String] = []
        let tailer = SessionFileTailer { line, _ in lines.append(line) }
        defer { tailer.stop() }
        tailer.register(file, offset: .beginning)
        tailer.processChangedFiles([file])

        try! FileManager.default.removeItem(at: file)
        try! Data("{\"new\":1}\n".utf8).write(to: file)
        tailer.processChangedFiles([file])

        XCTAssertEqual(lines, ["{\"old\":1}", "{\"new\":1}"])
    }

    func testMalformedNewlineTerminatedUTF8IsSkippedWithoutWedgingLaterRecords() {
        let file = dir.appendingPathComponent("invalid.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        var lines: [String] = []
        let tailer = SessionFileTailer { line, _ in lines.append(line) }
        defer { tailer.stop() }
        tailer.register(file, offset: .beginning)
        var records = Data([0xF0, 0x9F, 0x0A])
        records.append(Data("{\"later\":true}\n".utf8))
        write(records, to: file)
        tailer.processChangedFiles([file])

        XCTAssertEqual(lines, ["{\"later\":true}"])

        append("{\"after\":true}\n", to: file)
        tailer.processChangedFiles([file])
        XCTAssertEqual(lines, ["{\"later\":true}", "{\"after\":true}"])
    }

    func testRecoveryScanReadsGrowthWithoutSameSizeContentVerification() {
        let file = dir.appendingPathComponent("recovery.jsonl")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        var lines: [String] = []
        let tailer = SessionFileTailer { line, _ in lines.append(line) }
        defer { tailer.stop() }
        tailer.register(file, offset: .end)

        append("{\"missed\":true}\n", to: file)
        tailer.recoverPotentialChanges([file])

        XCTAssertEqual(lines, ["{\"missed\":true}"])
    }

    func testTailSnapshotStartsAtACompleteUTF8Record() {
        let file = dir.appendingPathComponent("snapshot-utf8.jsonl")
        let oversizedPrefix = "{\"ignored\":\"🎉\"}\n"
        let retained = "{\"retained\":true}\n"
        try! Data((oversizedPrefix + retained).utf8).write(to: file)

        let snapshot = SessionFileTailer.readTailSnapshot(
            of: file,
            maxBytes: UInt64(Data(retained.utf8).count + 2)
        )

        XCTAssertEqual(snapshot.lines, ["{\"retained\":true}"])
        XCTAssertEqual(snapshot.resumeOffset, UInt64(Data((oversizedPrefix + retained).utf8).count))
    }

    func testTailSnapshotPreservesAnIncompleteFinalRecordForEventDelivery() {
        let file = dir.appendingPathComponent("snapshot-partial.jsonl")
        let complete = "{\"old\":true}\n"
        let partial = "{\"escaped\":tr"
        try! Data((complete + partial).utf8).write(to: file)

        let snapshot = SessionFileTailer.readTailSnapshot(of: file, maxBytes: 1_024)
        XCTAssertEqual(snapshot.lines, ["{\"old\":true}"])
        XCTAssertEqual(snapshot.resumeOffset, UInt64(Data(complete.utf8).count))

        var delivered: [String] = []
        let tailer = SessionFileTailer { line, _ in delivered.append(line) }
        defer { tailer.stop() }
        tailer.register(file, offset: .absolute(snapshot.resumeOffset))
        append("ue}\n", to: file)
        tailer.processChangedFiles([file])

        XCTAssertEqual(delivered, ["{\"escaped\":true}"])
    }
}

/// One tracked file, read the way a reconciliation scan reads it.
private final class PolledTailer {
    private let file: URL
    private let tailer: SessionFileTailer

    init(file: URL, onLine: @escaping SessionFileTailer.LineHandler) {
        self.file = file
        tailer = SessionFileTailer(onLine: onLine)
    }

    func pollOnce() {
        tailer.reconcile(currentFiles: [file]) { _ in .end }
        tailer.recoverPotentialChanges([file])
    }

    func stop() {
        tailer.stop()
    }
}
