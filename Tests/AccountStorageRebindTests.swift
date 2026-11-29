import XCTest
import GRDB
@testable import masko

@MainActor
final class AccountStorageRebindTests: XCTestCase {
    func testNotificationStoreCanRebindToAUserScopedDatabase() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-rebind-\(UUID().uuidString)", isDirectory: true)
        let anonymous = root.appendingPathComponent("anonymous", isDirectory: true)
        let user = root.appendingPathComponent("user", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = NotificationStore(storageDirectory: anonymous)
        XCTAssertEqual(store.unread, 0)

        store.rebind(database: AppDatabase(directory: user))

        XCTAssertEqual(store.unread, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: user.appendingPathComponent("masko.db").path))
    }

    func testTokenLedgerCanRebindToAUserScopedDatabase() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-ledger-rebind-\(UUID().uuidString)", isDirectory: true)
        let anonymous = root.appendingPathComponent("anonymous", isDirectory: true)
        let user = root.appendingPathComponent("user", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let ledger = TokenLedger(database: AppDatabase(directory: anonymous))
        XCTAssertEqual(ledger.lifetimeTokens, 0)

        ledger.rebind(database: AppDatabase(directory: user))

        XCTAssertEqual(ledger.lifetimeTokens, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: user.appendingPathComponent("masko.db").path))
    }

    func testAccountDatabaseImportCopiesAnonymousTokenAndOffsetRows() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-db-import-\(UUID().uuidString)", isDirectory: true)
        let anonymousDirectory = root.appendingPathComponent("anonymous", isDirectory: true)
        let userDirectory = root.appendingPathComponent("user", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let anonymous = AppDatabase(directory: anonymousDirectory)
        try anonymous.dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO token_events (
                        session_id, source, project, model, input_tokens, output_tokens,
                        cache_read_tokens, cache_creation_tokens, timestamp
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: ["session-a", "codex", "/tmp/project", "model-a", 10, 5, 1, 2, 123.0]
            )
            try db.execute(
                sql: "INSERT INTO file_offsets (key, offset) VALUES (?, ?)",
                arguments: ["session-a", 42]
            )
        }

        let user = AppDatabase(
            userId: "user-a",
            rootOverride: userDirectory
        )
        XCTAssertEqual(
            try user.transferAnonymousAccountRows(from: anonymous),
            .transferred
        )

        let copied = try user.dbQueue.read { db in
            let tokenCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM token_events WHERE session_id='session-a'") ?? 0
            let offset = try Int.fetchOne(db, sql: "SELECT offset FROM file_offsets WHERE key='session-a'") ?? 0
            return (tokenCount, offset)
        }

        XCTAssertEqual(copied.0, 1)
        XCTAssertEqual(copied.1, 42)

        let anonymousRowsRemaining = try anonymous.dbQueue.read { db in
            let tokens = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM token_events") ?? 0
            let offsets = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM file_offsets") ?? 0
            return tokens + offsets
        }
        XCTAssertEqual(anonymousRowsRemaining, 0)
    }

    func testAccountDatabaseImportInvalidatesTokenTotalsCache() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-db-import-totals-\(UUID().uuidString)", isDirectory: true)
        let anonymousDirectory = root.appendingPathComponent("anonymous", isDirectory: true)
        let userDirectory = root.appendingPathComponent("user", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let anonymous = AppDatabase(directory: anonymousDirectory)
        try anonymous.dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO token_events (
                        session_id, source, project, model, input_tokens, output_tokens,
                        cache_read_tokens, cache_creation_tokens, timestamp
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: ["anonymous-session", "codex", "/tmp/project", "model-a", 10, 5, 0, 0, Date().timeIntervalSince1970]
            )
        }

        let user = AppDatabase(
            userId: "user-a",
            rootOverride: userDirectory
        )
        try user.dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO token_totals (
                        key, lifetime_tokens, lifetime_input_tokens, lifetime_output_tokens,
                        today_start, today_tokens, initialized
                    ) VALUES ('global', 999, 999, 0, ?, 999, 1)
                """,
                arguments: [Calendar.current.startOfDay(for: Date()).timeIntervalSince1970]
            )
        }

        XCTAssertEqual(
            try user.transferAnonymousAccountRows(from: anonymous),
            .transferred
        )

        let ledger = TokenLedger(database: user)
        ledger.refreshTotals()
        let deadline = Date().addingTimeInterval(1)
        while ledger.lifetimeTokens != 15 && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }

        XCTAssertEqual(ledger.lifetimeTokens, 15)
    }

    func testAccountDatabaseRejectsImportFromAnotherSignedInAccount() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-db-cross-account-import-\(UUID().uuidString)", isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("source-user", isDirectory: true)
        let destinationDirectory = root.appendingPathComponent("destination-user", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = AppDatabase(
            userId: "user-a",
            rootOverride: sourceDirectory
        )
        try source.dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO token_events (
                        session_id, source, project, model, input_tokens, output_tokens,
                        cache_read_tokens, cache_creation_tokens, timestamp
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: ["private-session", "codex", "/tmp/private", "model-a", 10, 5, 0, 0, 123.0]
            )
        }

        let destination = AppDatabase(
            userId: "user-b",
            rootOverride: destinationDirectory
        )

        XCTAssertThrowsError(try destination.transferAnonymousAccountRows(from: source)) { error in
            guard case AppDatabase.AccountImportError.sourceIsSignedInAccount = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        let copiedCount = try destination.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM token_events") ?? 0
        }
        XCTAssertEqual(copiedCount, 0)
    }

    func testConsumedAnonymousRowsCannotReplayIntoAnotherAccount() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-db-anonymous-replay-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let anonymous = AppDatabase(directory: root.appendingPathComponent("anonymous", isDirectory: true))
        try anonymous.dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO token_events (
                        session_id, source, project, model, input_tokens, output_tokens,
                        cache_read_tokens, cache_creation_tokens, timestamp
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: ["anonymous-session", "codex", "/tmp/project", "model-a", 10, 5, 0, 0, 123.0]
            )
            try db.execute(sql: "INSERT INTO file_offsets (key, offset) VALUES ('anonymous-session', 42)")
            try db.execute(sql: """
                INSERT INTO notifications (
                    id, kind, category, source, title, created_at, payload_type
                ) VALUES ('anonymous-notification', 'info', 'agent', 'codex', 'Private', '2026-07-20T00:00:00Z', 'none')
            """)
            try db.execute(sql: """
                INSERT INTO token_totals (
                    key, lifetime_tokens, lifetime_input_tokens, lifetime_output_tokens,
                    today_start, today_tokens, initialized
                ) VALUES ('global', 15, 10, 5, 0, 15, 1)
            """)
        }

        let firstAccount = AppDatabase(
            userId: "user-a",
            rootOverride: root.appendingPathComponent("user-a", isDirectory: true)
        )
        XCTAssertEqual(
            try firstAccount.transferAnonymousAccountRows(from: anonymous),
            .transferred
        )

        let secondAccount = AppDatabase(
            userId: "user-b",
            rootOverride: root.appendingPathComponent("user-b", isDirectory: true)
        )
        XCTAssertEqual(
            try secondAccount.transferAnonymousAccountRows(from: anonymous),
            .noData
        )

        let copiedTables = [
            "token_events", "file_offsets", "notifications",
        ]
        for table in copiedTables {
            XCTAssertEqual(try rowCount(in: firstAccount, table: table), 1, "\(table) should transfer once")
            XCTAssertEqual(try rowCount(in: anonymous, table: table), 0, "\(table) should be consumed")
            XCTAssertEqual(try rowCount(in: secondAccount, table: table), 0, "\(table) must not replay")
        }
        XCTAssertEqual(try rowCount(in: anonymous, table: "token_totals"), 0)
    }

    func testInterruptedClaimCanOnlyResumeForItsAccount() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-db-claim-resume-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let anonymous = AppDatabase(directory: root.appendingPathComponent("anonymous", isDirectory: true))
        try seedTokenEvent(in: anonymous, sessionId: "claimed-session")
        let firstAccount = AppDatabase(
            userId: "user-a",
            rootOverride: root.appendingPathComponent("user-a", isDirectory: true)
        )
        let secondAccount = AppDatabase(
            userId: "user-b",
            rootOverride: root.appendingPathComponent("user-b", isDirectory: true)
        )

        guard case .claimed = try anonymous.claimAnonymousAccountRows(for: "user-a") else {
            return XCTFail("Expected user A to claim the anonymous rows")
        }
        XCTAssertEqual(
            try secondAccount.transferAnonymousAccountRows(from: anonymous),
            .pendingForDifferentAccount
        )
        XCTAssertEqual(try rowCount(in: secondAccount, table: "token_events"), 0)

        XCTAssertEqual(
            try firstAccount.transferAnonymousAccountRows(from: anonymous),
            .transferred
        )
        XCTAssertEqual(try rowCount(in: firstAccount, table: "token_events"), 1)
        XCTAssertEqual(try rowCount(in: anonymous, table: "token_events"), 0)
    }

    func testInterruptedCleanupDoesNotDuplicateDestinationRows() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("masko-db-copy-resume-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let anonymous = AppDatabase(directory: root.appendingPathComponent("anonymous", isDirectory: true))
        try seedTokenEvent(in: anonymous, sessionId: "copied-session")
        let account = AppDatabase(
            userId: "user-a",
            rootOverride: root.appendingPathComponent("user-a", isDirectory: true)
        )

        let claim: AppDatabase.AnonymousAccountTransferClaim
        switch try anonymous.claimAnonymousAccountRows(for: "user-a") {
        case .claimed(let value):
            claim = value
        default:
            return XCTFail("Expected an anonymous transfer claim")
        }
        try account.copyClaimedAnonymousAccountRows(from: anonymous, claim: claim)
        XCTAssertEqual(try rowCount(in: account, table: "token_events"), 1)
        XCTAssertEqual(try rowCount(in: anonymous, table: "token_events"), 1)

        XCTAssertEqual(
            try account.transferAnonymousAccountRows(from: anonymous),
            .transferred
        )
        XCTAssertEqual(try rowCount(in: account, table: "token_events"), 1)
        XCTAssertEqual(try rowCount(in: anonymous, table: "token_events"), 0)
        XCTAssertEqual(try rowCount(in: account, table: "account_transfer_receipts"), 1)
    }

    private func seedTokenEvent(in database: AppDatabase, sessionId: String) throws {
        try database.dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO token_events (
                        session_id, source, project, model, input_tokens, output_tokens,
                        cache_read_tokens, cache_creation_tokens, timestamp
                    ) VALUES (?, 'codex', '/tmp/project', 'model-a', 10, 5, 0, 0, 123)
                """,
                arguments: [sessionId]
            )
        }
    }

    private func rowCount(in database: AppDatabase, table: String) throws -> Int {
        try database.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \"\(table)\"") ?? 0
        }
    }
}
