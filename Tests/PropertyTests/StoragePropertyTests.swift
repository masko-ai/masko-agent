import Foundation
import GRDB
import XCTest
@testable import masko

/// Rules of what Masko Agent keeps on disk: the move into the account
/// folder, rows saved before sign-in, test isolation, the session check
/// and the install token.
@MainActor
final class StoragePropertyTests: PropertySuite {
    // STORE-01 (masko-desktop root migration history): the move into the user's folder also moved the open database files.
    func testTheMigrationMovesOnlyJSONFilesAndNeverOverwrites() throws {
        let sandbox = TestSandbox()
        defer { sandbox.cleanup() }
        let names = ["mascots.json", "sessions.json", "masko.db", "masko.db-wal", "masko.db-shm", "update-channel.json"]
        forAll(runs: 120, generate: { g in
            (atRoot: Set(g.subset(names)), atDestination: Set(g.subset(["mascots.json", "sessions.json"])))
        }) { input in
            let root = sandbox.directory.appendingPathComponent(UUID().uuidString)
            let destination = root.appendingPathComponent("user")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            for name in input.atRoot { try Data("root \(name)".utf8).write(to: root.appendingPathComponent(name)) }
            for name in input.atDestination { try Data("kept \(name)".utf8).write(to: destination.appendingPathComponent(name)) }
            LocalStorage.migrateJSONFiles(from: root, to: destination)
            for name in names {
                let atRoot = try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
                let atDestination = try? String(contentsOf: destination.appendingPathComponent(name), encoding: .utf8)
                switch name {
                case "mascots.json", "sessions.json":
                    if input.atDestination.contains(name) {
                        try expectEqual(atDestination, "kept \(name)", "\(name) at the destination was overwritten")
                    } else if input.atRoot.contains(name) {
                        try expectEqual(atDestination, "root \(name)", "\(name) was not moved")
                    }
                    try expect(atRoot == nil, "\(name) stayed at the root")
                default:
                    try expectEqual(atRoot, input.atRoot.contains(name) ? "root \(name)" : nil, "\(name) at the root changed")
                    try expect(atDestination == nil, "\(name) was moved into the account folder")
                }
            }
        }
    }

    // STORE-02 (masko-desktop AppDatabase claim history): rows saved before sign-in were imported twice or into a second account.
    func testAnonymousRowsEndInAtMostOneAccountWhateverTheSignInsAndInterruptions() throws {
        let sandbox = TestSandbox()
        defer { sandbox.cleanup() }
        enum Stop { case afterClaim, afterCopy, done }
        forAll(runs: 60, generate: { g in
            (rows: g.int(1...4), attempts: g.array(1...5) { g in (user: g.int(0...1), stop: g.pick([Stop.afterClaim, .afterCopy, .done])) })
        }) { input in
            let base = sandbox.directory.appendingPathComponent(UUID().uuidString)
            let anonymous = AppDatabase(userId: nil, rootOverride: base.appendingPathComponent("root"))
            let ledger = TokenLedger(database: anonymous)
            for index in 0..<input.rows {
                ledger.record(event: AgentEvent(hookEventName: "Stop", sessionId: "anon", source: "t", inputTokens: 10 + index, outputTokens: 1))
            }
            let accounts = (0...1).map { AppDatabase(userId: "u\($0)", rootOverride: base.appendingPathComponent("u\($0)")) }
            for attempt in input.attempts {
                let account = accounts[attempt.user]
                switch attempt.stop {
                case .done:
                    _ = try account.transferAnonymousAccountRows(from: anonymous)
                case .afterClaim, .afterCopy:
                    guard case let .claimed(claim) = try anonymous.claimAnonymousAccountRows(for: "u\(attempt.user)") else { continue }
                    if attempt.stop == .afterCopy { try account.copyClaimedAnonymousAccountRows(from: anonymous, claim: claim) }
                }
            }
            let counts = try accounts.map { account in
                try account.dbQueue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM token_events") ?? 0 }
            }
            for count in counts { try expect(count == 0 || count == input.rows, "an account holds \(count) of \(input.rows) rows: \(input.attempts)") }
            try expect(counts.filter { $0 > 0 }.count <= 1, "rows saved before sign-in reached two accounts: \(input.attempts)")
        }
    }

    // STORE-03 (masko-desktop test isolation history): tests wrote into the user's real folders.
    func testUnderXCTestEveryStoragePathIsInTheTemporaryFolder() {
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.path
        forAll(runs: 100, generate: { g in g.optional(0.6) { $0.identifier() } }) { user in
            let paths = [
                LocalStorage.appSupportDir.path,
                LocalStorage.userScopedDir(for: user).path,
                AgentInstallToken.fileURL.path,
            ]
            for path in paths {
                try expect(URL(fileURLWithPath: path).standardizedFileURL.path.hasPrefix(temporary), "\(path) is outside the temporary folder")
            }
            if let user { try? FileManager.default.removeItem(at: LocalStorage.userScopedDir(for: user)) }
        }
        // One preferences domain, whatever the process's bundle id.
        let key = "store-03-\(UUID().uuidString)"
        UserDefaults.app.set(true, forKey: key)
        defer { UserDefaults.app.removeObject(forKey: key) }
        XCTAssertNil(UserDefaults.standard.object(forKey: key), "the app's preferences are the process's own domain")
    }

    // STORE-05 (masko-desktop session check history): a dead login still showed as signed in.
    func testOnlyARefusalClearsTheStoredSession() {
        forAll(runs: 500, generate: { g in g.pick([200, 201, 204, 301, 304, 400, 401, 403, 404, 409, 429, 500, 502, 503, g.int(100...599)]) }) { status in
            let clears = AuthService.rejectsStoredSession(status: status)
            try expectEqual(clears, [401, 403, 409].contains(status), "status \(status)")
            if status >= 500 || status < 300 { try expect(!clears, "status \(status) signed the person out") }
        }
    }

    // STORE-07 (masko-desktop install token history): a token file copied from another Mac or app was reused.
    func testAStoredTokenIsUsedOnlyByItsOwnerOrAdoptedFromBeforeOwners() {
        let owner = String(repeating: "a", count: 64)
        forAll(runs: 500, generate: { g -> (token: String, line: Int, extra: String) in
            let valid = "mai_" + g.string(36...60, from: Gen.alphanumeric + ["_", "-"])
            let token = g.pick([valid, valid, "mai_short", "xyz_" + String(valid.dropFirst(4)), valid + " space", ""])
            return (token, g.int(0...3), g.pick(["", "\n", "\n\n"]))
        }) { input in
            let other = String(repeating: "b", count: 64)
            let text: String
            switch input.line {
            case 0: text = input.token + input.extra
            case 1: text = input.token + "\n" + owner + input.extra
            case 2: text = input.token + "\n" + other + input.extra
            default: text = "\n" + input.token
            }
            let read = AgentInstallToken.token(fromFile: text, owner: owner)
            let first = text.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) }
            let validToken = first.map(AgentInstallToken.isToken) ?? false
            let expected = validToken && input.line != 2 ? first : nil
            try expectEqual(read, expected, "token read from \(text.debugDescription)")
        }
    }
}
