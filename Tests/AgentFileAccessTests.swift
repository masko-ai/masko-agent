import Darwin
import Foundation
import XCTest
@testable import masko

/// Reads of agent-supplied paths stay inside the agent folders and never
/// follow a symlink as the last component.
final class AgentFileAccessTests: XCTestCase {
    private var base: URL!
    private var root: URL!
    private var outside: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-file-access-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        root = base.appendingPathComponent("claude/projects", isDirectory: true)
        outside = base.appendingPathComponent("secret", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("proj"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try "secret".write(to: outside.appendingPathComponent("key.txt"), atomically: true, encoding: .utf8)
        try "transcript".write(to: root.appendingPathComponent("proj/s.jsonl"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    private func read(_ path: String, roots: [String]? = nil) -> String? {
        AgentFileAccess.readTrusted(path: path, allowedRoots: roots ?? [root.path], maxBytes: 1_024)
            .map { String(decoding: $0, as: UTF8.self) }
    }

    func testReadsRegularFileInsideRoot() {
        XCTAssertEqual(read(root.appendingPathComponent("proj/s.jsonl").path), "transcript")
    }

    func testRefusesPathOutsideRoot() {
        XCTAssertNil(read(outside.appendingPathComponent("key.txt").path))
    }

    func testRefusesDotDotEscape() {
        XCTAssertNil(read(root.path + "/proj/../../../secret/key.txt"))
    }

    func testRefusesRelativePath() {
        XCTAssertNil(read("proj/s.jsonl"))
    }

    func testRefusesSymlinkAsLastComponent() throws {
        let link = root.appendingPathComponent("proj/link.jsonl")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside.appendingPathComponent("key.txt"))
        XCTAssertNil(read(link.path))
        XCTAssertNil(AgentFileAccess.openNoFollow(link))
        XCTAssertFalse(AgentFileAccess.isPlainFile(link))
    }

    func testRefusesSymlinkedFolderLeavingTheRoot() throws {
        let linkedDir = root.appendingPathComponent("evil")
        try FileManager.default.createSymbolicLink(at: linkedDir, withDestinationURL: outside)
        XCTAssertNil(read(linkedDir.path + "/key.txt"))
        XCTAssertFalse(AgentFileAccess.isPlainDirectory(linkedDir))
    }

    func testFollowsASymlinkedRoot() throws {
        // Dotfile managers often make ~/.claude a symlink.
        let linkedRoot = base.appendingPathComponent("linked-projects")
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: root)
        XCTAssertEqual(
            read(linkedRoot.path + "/proj/s.jsonl", roots: [linkedRoot.path]),
            "transcript"
        )
    }

    func testRefusesFifoWithoutBlocking() throws {
        let fifo = root.appendingPathComponent("proj/pipe.jsonl")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        XCTAssertNil(read(fifo.path))
        XCTAssertNil(AgentFileAccess.openNoFollow(fifo))
    }

    func testRefusesDirectories() {
        XCTAssertNil(read(root.appendingPathComponent("proj").path))
    }

    func testReadIsCapped() throws {
        let big = root.appendingPathComponent("proj/big.jsonl")
        try Data(repeating: 65, count: 5_000).write(to: big)
        XCTAssertEqual(AgentFileAccess.readTrusted(path: big.path, allowedRoots: [root.path], maxBytes: 10)?.count, 10)
    }

    func testMissingRootRefusesEverything() {
        XCTAssertNil(read(root.appendingPathComponent("proj/s.jsonl").path, roots: [base.path + "/missing"]))
    }

    func testIsPathInsideDoesNotMatchSiblingPrefix() {
        XCTAssertTrue(AgentFileAccess.isPath("/a/projects/x", inside: "/a/projects"))
        XCTAssertTrue(AgentFileAccess.isPath("/a/projects", inside: "/a/projects/"))
        XCTAssertFalse(AgentFileAccess.isPath("/a/projects-evil/x", inside: "/a/projects"))
    }
}

/// The local API token: a transient store error never replaces the stored
/// token, and the file mirror is private.
final class HTTPTokenStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("http-token-\(UUID().uuidString)/.masko-agent", isDirectory: true)
        HTTPTokenFile.directoryOverrideForTesting = directory
    }

    override func tearDownWithError() throws {
        HTTPTokenFile.directoryOverrideForTesting = nil
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
    }

    func testFoundTokenIsKept() {
        let resolution = HTTPToken.resolve(stored: .found("stored"), mirrored: "file", generate: { "new" })
        XCTAssertEqual(resolution, .init(token: "stored", persist: false))
    }

    func testMissingTokenIsGeneratedAndPersisted() {
        let resolution = HTTPToken.resolve(stored: .notFound, mirrored: nil, generate: { "new" })
        XCTAssertEqual(resolution, .init(token: "new", persist: true))
    }

    func testFailedReadNeverOverwritesTheStoredToken() {
        // errSecInteractionNotAllowed: a Keychain that is not unlocked yet.
        let withMirror = HTTPToken.resolve(stored: .failed(-25308), mirrored: "file", generate: { "new" })
        XCTAssertEqual(withMirror, .init(token: "file", persist: false))
        let withoutMirror = HTTPToken.resolve(stored: .failed(-25308), mirrored: nil, generate: { "new" })
        XCTAssertEqual(withoutMirror, .init(token: "new", persist: false))
    }

    func testTokenFileIsPrivate() throws {
        try HTTPTokenFile.write("abc")
        XCTAssertEqual(HTTPTokenFile.read(), "abc")
        XCTAssertEqual(HTTPTokenFile.filePermissions(), 0o600)
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    func testTokenFileRewriteFixesLoosePermissions() throws {
        try HTTPTokenFile.write("abc")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: HTTPTokenFile.path)
        try HTTPTokenFile.write("abc")
        XCTAssertEqual(HTTPTokenFile.filePermissions(), 0o600)
    }

    func testWriteCurrentMatchesTheServerToken() throws {
        try HTTPTokenFile.writeCurrent()
        XCTAssertTrue(HTTPTokenFile.isCurrent())
        XCTAssertEqual(HTTPTokenFile.verify().status, .ok)
    }

    func testSymlinkedTokenFileIsNotRead() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.deletingLastPathComponent().appendingPathComponent("elsewhere")
        try "abc".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: HTTPTokenFile.url, withDestinationURL: target)
        XCTAssertNil(HTTPTokenFile.read())
        // A write replaces the symlink with a private file.
        try HTTPTokenFile.write("abc")
        XCTAssertEqual(HTTPTokenFile.read(), "abc")
        XCTAssertTrue(AgentFileAccess.isPlainFile(HTTPTokenFile.url))
    }
}

/// AppleScript source built from folder names cannot be broken out of.
final class AppleScriptTextTests: XCTestCase {
    func testPlainTextIsQuoted() {
        XCTAssertEqual(AppleScriptText.literal("masko"), "\"masko\"")
    }

    func testQuotesAndBackslashesAreEscaped() {
        XCTAssertEqual(AppleScriptText.literal(#"a"b"#), #""a\"b""#)
        XCTAssertEqual(AppleScriptText.literal(#"a\b"#), #""a\\b""#)
    }

    func testInjectionFolderNameStaysOneLiteral() throws {
        // The folder name from the security review: with only quotes
        // escaped, `\"` closed the string and ran `do shell script`.
        let name = #"a\" & (do shell script "touch /tmp/pwned") --"#
        let literal = AppleScriptText.literal(name)
        let source = "return \(literal)"
        let script = try XCTUnwrap(NSAppleScript(source: source))
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        XCTAssertNil(error)
        XCTAssertEqual(result.stringValue, name)
    }
}

/// hook-sender is refreshed by content, so an update always installs the
/// copy that sends the token.
final class HookSenderBinaryInstallTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("hook-sender-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testReplacesANewerButDifferentCopy() throws {
        let source = directory.appendingPathComponent("bundled")
        let dest = directory.appendingPathComponent("hooks/hook-sender")
        try Data("new binary".utf8).write(to: source)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old binary".utf8).write(to: dest)
        // The installed copy looks newer, which made the old mtime check
        // keep it.
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(3_600)],
            ofItemAtPath: dest.path
        )

        try HookInstaller.installBinary(from: source, to: dest)

        XCTAssertEqual(try Data(contentsOf: dest), Data("new binary".utf8))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: dest.path))
        XCTAssertTrue(HookInstaller.isSameBinary(source, dest))
    }

    func testSameCopyIsLeftInPlace() throws {
        let source = directory.appendingPathComponent("bundled")
        let dest = directory.appendingPathComponent("hook-sender")
        try Data("same".utf8).write(to: source)
        try HookInstaller.installBinary(from: source, to: dest)
        let inode = try FileManager.default.attributesOfItem(atPath: dest.path)[.systemFileNumber] as? NSNumber

        try HookInstaller.installBinary(from: source, to: dest)

        let after = try FileManager.default.attributesOfItem(atPath: dest.path)[.systemFileNumber] as? NSNumber
        XCTAssertEqual(inode, after)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(Set(leftovers), ["bundled", "hook-sender"])
    }
}
