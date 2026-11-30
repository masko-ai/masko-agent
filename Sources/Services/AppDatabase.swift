import Foundation
import GRDB

/// Single app-wide SQLite database at `{appSupportDir}/{userId?}/masko.db`.
/// WAL mode for crash safety + concurrent reads. Schema managed via GRDB's DatabaseMigrator.
///
/// Everything account-owned goes here: token usage ledger, Codex file offsets,
/// notifications. One file per user, one connection pool, one migration history.
///
/// # Scoping
/// - Before sign-in: opens at `{appSupportDir}/masko.db` (root, anonymous)
/// - After sign-in: opens at `{appSupportDir}/{userId}/masko.db` only
/// - First sign-in claims anonymous rows for the validated account, copies
///   them idempotently, then consumes the anonymous source.
final class AppDatabase: @unchecked Sendable {
    enum AccountImportError: LocalizedError {
        case destinationIsAnonymous
        case destinationAccountMismatch
        case sourceIsSignedInAccount

        var errorDescription: String? {
            switch self {
            case .destinationIsAnonymous:
                "Anonymous account data can only be imported into a signed-in account."
            case .destinationAccountMismatch:
                "The anonymous account transfer belongs to a different signed-in account."
            case .sourceIsSignedInAccount:
                "Data from one signed-in account cannot be imported into another account."
            }
        }
    }

    enum AnonymousAccountTransferResult: Equatable {
        case noData
        case transferred
        case pendingForDifferentAccount
    }

    struct AnonymousAccountTransferClaim: Equatable {
        let id: String
        let destinationUserId: String
    }

    enum AnonymousAccountTransferClaimResult: Equatable {
        case noData
        case claimed(AnonymousAccountTransferClaim)
        case claimedByDifferentAccount
    }

    /// Global instance, initialized with whatever userId the cached auth
    /// state exposes on launch. Fresh installs start at root and only move
    /// into a userId folder after first successful sign-in (driven by
    /// `AppStore.rebindAccountStorageForAccountSwitch` in the app wiring layer).
    static let shared = AppDatabase(userId: LocalStorage.currentUserId)

    let dbQueue: DatabaseQueue
    let directory: URL
    let ownerUserId: String?

    /// - Parameters:
    ///   - userId: optional signed-in user id. Nil → use root (pre-signin / tests).
    ///   - rootOverride: test hook; production passes nil (uses `LocalStorage.appSupportDir`).
    init(userId: String? = nil, rootOverride: URL? = nil) {
        let dir: URL
        if let rootOverride {
            dir = rootOverride
        } else {
            dir = LocalStorage.userScopedDir(for: userId)
        }
        self.directory = dir
        self.ownerUserId = userId
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("masko.db")

        do {
            var config = Configuration()
            // Several AppDatabase objects can open the same masko.db (the
            // shared one, an account switch, a sign-out reconcile, a ledger's
            // totals backfill still running on the old one). Without a busy
            // timeout a write that meets another connection's write fails at
            // once with "database is locked" and the token row is dropped.
            config.busyMode = .timeout(10)
            config.prepareDatabase { db in
                try db.execute(sql: "PRAGMA journal_mode = WAL")
                try db.execute(sql: "PRAGMA synchronous = FULL")
            }
            self.dbQueue = try DatabaseQueue(path: dbURL.path, configuration: config)
            try Self.migrator.migrate(dbQueue)
        } catch {
            fatalError("[AppDatabase] could not open \(dbURL.path): \(error)")
        }
    }

    /// Test-friendly initializer — opens a DB at an explicit directory,
    /// bypassing user scoping and migrations.
    convenience init(directory: URL) {
        self.init(userId: nil, rootOverride: directory)
    }

    /// Transfers anonymous rows into this signed-in database without exposing
    /// them to another account if the app exits between phases.
    ///
    /// The source claim is durable and account-bound. The destination copy and
    /// receipt commit together, so retries cannot duplicate append-only rows.
    /// Source cleanup happens last and is safe to resume after a crash.
    func transferAnonymousAccountRows(
        from source: AppDatabase
    ) throws -> AnonymousAccountTransferResult {
        guard source.directory != directory else { return .noData }
        guard ownerUserId != nil else {
            throw AccountImportError.destinationIsAnonymous
        }
        guard source.ownerUserId == nil else {
            throw AccountImportError.sourceIsSignedInAccount
        }
        guard let ownerUserId else { return .noData }
        switch try source.claimAnonymousAccountRows(for: ownerUserId) {
        case .noData:
            return .noData
        case .claimedByDifferentAccount:
            return .pendingForDifferentAccount
        case .claimed(let claim):
            try copyClaimedAnonymousAccountRows(from: source, claim: claim)
            try source.completeAnonymousAccountTransfer(claim)
            return .transferred
        }
    }

    func claimAnonymousAccountRows(
        for destinationUserId: String
    ) throws -> AnonymousAccountTransferClaimResult {
        guard ownerUserId == nil else {
            throw AccountImportError.sourceIsSignedInAccount
        }

        return try dbQueue.write { db in
            if let row = try Row.fetchOne(
                db,
                sql: """
                    SELECT transfer_id, destination_user_id
                    FROM anonymous_account_transfer_claim
                    WHERE singleton = 1
                """
            ) {
                let claim = AnonymousAccountTransferClaim(
                    id: row["transfer_id"],
                    destinationUserId: row["destination_user_id"]
                )
                return claim.destinationUserId == destinationUserId
                    ? .claimed(claim)
                    : .claimedByDifferentAccount
            }

            let tables = [
                "token_events", "file_offsets", "notifications",
            ]
            var hasRows = false
            for table in tables where !hasRows {
                hasRows = (try Int.fetchOne(
                    db,
                    sql: "SELECT EXISTS(SELECT 1 FROM \"\(table)\" LIMIT 1)"
                ) ?? 0) == 1
            }
            guard hasRows else { return .noData }

            let claim = AnonymousAccountTransferClaim(
                id: UUID().uuidString,
                destinationUserId: destinationUserId
            )
            try db.execute(
                sql: """
                    INSERT INTO anonymous_account_transfer_claim (
                        singleton, transfer_id, destination_user_id, claimed_at
                    ) VALUES (1, ?, ?, ?)
                """,
                arguments: [claim.id, claim.destinationUserId, Date().timeIntervalSince1970]
            )
            return .claimed(claim)
        }
    }

    func copyClaimedAnonymousAccountRows(
        from source: AppDatabase,
        claim: AnonymousAccountTransferClaim
    ) throws {
        guard ownerUserId == claim.destinationUserId else {
            throw AccountImportError.destinationAccountMismatch
        }
        guard source.ownerUserId == nil else {
            throw AccountImportError.sourceIsSignedInAccount
        }

        let sourcePath = source.directory.appendingPathComponent("masko.db").path
        guard FileManager.default.fileExists(atPath: sourcePath) else { return }

        let copySpecs: [(table: String, columns: [String])] = [
            (
                "token_events",
                [
                    "session_id", "model", "input_tokens", "output_tokens",
                    "cache_read_tokens", "cache_creation_tokens", "timestamp",
                    "source", "project"
                ]
            ),
            ("file_offsets", ["key", "offset"]),
            (
                "notifications",
                [
                    "id", "kind", "category", "priority", "source", "source_id",
                    "title", "body", "created_at", "is_read", "read_at", "resolution",
                    "resolved_at", "snoozed_until", "archived_at", "is_active",
                    "payload_type", "payload"
                ]
            )
        ]

        try dbQueue.writeWithoutTransaction { db in
            try db.execute(sql: "ATTACH DATABASE ? AS source_db", arguments: [sourcePath])
            defer { try? db.execute(sql: "DETACH DATABASE source_db") }

            try db.inTransaction {
                let alreadyCopied = (try Int.fetchOne(
                    db,
                    sql: """
                        SELECT EXISTS(
                            SELECT 1 FROM account_transfer_receipts
                            WHERE transfer_id = ?
                        )
                    """,
                    arguments: [claim.id]
                ) ?? 0) == 1
                if alreadyCopied { return .commit }

                for spec in copySpecs {
                    let columns = spec.columns.map { "\"\($0)\"" }.joined(separator: ", ")
                    try db.execute(sql: """
                        INSERT OR IGNORE INTO "\(spec.table)" (\(columns))
                        SELECT \(columns) FROM source_db."\((spec.table))"
                    """)
                }

                try db.execute(sql: "DELETE FROM token_totals WHERE key = 'global'")
                try db.execute(
                    sql: """
                        INSERT INTO account_transfer_receipts (
                            transfer_id, source_kind, completed_at
                        ) VALUES (?, 'anonymous', ?)
                    """,
                    arguments: [claim.id, Date().timeIntervalSince1970]
                )
                return .commit
            }
        }
    }

    func completeAnonymousAccountTransfer(
        _ claim: AnonymousAccountTransferClaim
    ) throws {
        guard ownerUserId == nil else {
            throw AccountImportError.sourceIsSignedInAccount
        }
        try dbQueue.write { db in
            let matches = (try Int.fetchOne(
                db,
                sql: """
                    SELECT EXISTS(
                        SELECT 1 FROM anonymous_account_transfer_claim
                        WHERE singleton = 1
                          AND transfer_id = ?
                          AND destination_user_id = ?
                    )
                """,
                arguments: [claim.id, claim.destinationUserId]
            ) ?? 0) == 1
            guard matches else { return }

            for table in [
                "notifications", "file_offsets", "token_events", "token_totals",
            ] {
                try db.execute(sql: "DELETE FROM \"\(table)\"")
            }
            try db.execute(
                sql: """
                    DELETE FROM anonymous_account_transfer_claim
                    WHERE singleton = 1 AND transfer_id = ?
                """,
                arguments: [claim.id]
            )
        }
    }

    // MARK: - Migrations

    private static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()

        // Single idempotent initial schema. Runs once per DB. For installs
        // that already have token_events / file_offsets from the raw-SQLite3
        // era, IF NOT EXISTS makes this a no-op on those tables; only the
        // notifications table is genuinely created for upgraders.
        m.registerMigration("v1_schema") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS token_events (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    session_id TEXT NOT NULL,
                    model TEXT,
                    input_tokens INTEGER NOT NULL DEFAULT 0,
                    output_tokens INTEGER NOT NULL DEFAULT 0,
                    cache_read_tokens INTEGER NOT NULL DEFAULT 0,
                    cache_creation_tokens INTEGER NOT NULL DEFAULT 0,
                    timestamp REAL NOT NULL,
                    source TEXT,
                    project TEXT
                )
            """)
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_token_events_session ON token_events(session_id)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_token_events_timestamp ON token_events(timestamp)")

            // Upgraders from the pre-v2 raw-SQLite3 schema may be missing
            // source/project. Add them defensively.
            let columns = try db.columns(in: "token_events").map(\.name)
            if !columns.contains("source") {
                try db.execute(sql: "ALTER TABLE token_events ADD COLUMN source TEXT")
            }
            if !columns.contains("project") {
                try db.execute(sql: "ALTER TABLE token_events ADD COLUMN project TEXT")
            }

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS file_offsets (
                    key TEXT PRIMARY KEY,
                    offset INTEGER NOT NULL DEFAULT 0
                )
            """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS notifications (
                    id              TEXT PRIMARY KEY NOT NULL,
                    kind            TEXT NOT NULL,
                    category        TEXT NOT NULL,
                    priority        TEXT NOT NULL DEFAULT 'normal',
                    source          TEXT NOT NULL,
                    source_id       TEXT NOT NULL DEFAULT 'unknown',
                    title           TEXT NOT NULL,
                    body            TEXT,
                    created_at      TEXT NOT NULL,
                    is_read         INTEGER NOT NULL DEFAULT 0,
                    read_at         TEXT,
                    resolution      TEXT NOT NULL DEFAULT 'pending',
                    resolved_at     TEXT,
                    snoozed_until   TEXT,
                    archived_at     TEXT,
                    is_active       INTEGER NOT NULL DEFAULT 0,
                    payload_type    TEXT NOT NULL,
                    payload         BLOB
                )
            """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_notifications_feed
                    ON notifications(archived_at, created_at DESC)
            """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_notifications_pending
                    ON notifications(resolution, archived_at, snoozed_until, created_at)
                    WHERE resolution = 'pending' AND archived_at IS NULL
            """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_notifications_payload_type
                    ON notifications(payload_type, created_at DESC)
            """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_notifications_unread
                    ON notifications(is_read, archived_at)
                    WHERE is_read = 0 AND archived_at IS NULL
            """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_notifications_source_id
                    ON notifications(source_id, created_at DESC)
            """)
        }

        // Phase 2a: Masko app-layer tables.
        // app_installs — one row per installed app (system or third-party).
        // app_settings — per-app key-value settings written by the app or user.
        // app_activity — append-only log of notable app-level events for
        //                auditing, rate-limit enforcement, and future analytics.
        m.registerMigration("v2_schema") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS app_installs (
                    id              TEXT PRIMARY KEY NOT NULL,
                    app_id          TEXT NOT NULL,
                    version         TEXT NOT NULL,
                    runtime_kind    TEXT NOT NULL,
                    enabled         INTEGER NOT NULL DEFAULT 1,
                    installed_at    TEXT NOT NULL,
                    updated_at      TEXT NOT NULL
                )
            """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_app_installs_app_id
                    ON app_installs(app_id)
            """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_app_installs_enabled
                    ON app_installs(enabled, app_id)
            """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS app_settings (
                    id              INTEGER PRIMARY KEY AUTOINCREMENT,
                    app_install_id  TEXT NOT NULL,
                    key             TEXT NOT NULL,
                    value           BLOB,
                    updated_at      TEXT NOT NULL,
                    UNIQUE(app_install_id, key)
                )
            """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_app_settings_install
                    ON app_settings(app_install_id)
            """)

            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS app_activity (
                    id              INTEGER PRIMARY KEY AUTOINCREMENT,
                    app_install_id  TEXT NOT NULL,
                    event_kind      TEXT NOT NULL,
                    payload         BLOB,
                    created_at      TEXT NOT NULL
                )
            """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_app_activity_install
                    ON app_activity(app_install_id, created_at DESC)
            """)
        }

        m.registerMigration("v3_notification_source_id") { db in
            let columns = try db.columns(in: "notifications").map(\.name)
            if !columns.contains("source_id") {
                try db.execute(sql: "ALTER TABLE notifications ADD COLUMN source_id TEXT NOT NULL DEFAULT 'unknown'")
                try db.execute(sql: "UPDATE notifications SET source_id = source WHERE source_id = 'unknown'")
            }
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_notifications_source_id
                    ON notifications(source_id, created_at DESC)
            """)
        }

        m.registerMigration("v4_token_totals") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS token_totals (
                    key                     TEXT PRIMARY KEY NOT NULL,
                    lifetime_tokens         INTEGER NOT NULL DEFAULT 0,
                    lifetime_input_tokens   INTEGER NOT NULL DEFAULT 0,
                    lifetime_output_tokens  INTEGER NOT NULL DEFAULT 0,
                    today_start             REAL NOT NULL DEFAULT 0,
                    today_tokens            INTEGER NOT NULL DEFAULT 0,
                    initialized             INTEGER NOT NULL DEFAULT 0
                )
            """)
        }

        m.registerMigration("v5_account_transfer_state") { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS anonymous_account_transfer_claim (
                    singleton             INTEGER PRIMARY KEY NOT NULL CHECK (singleton = 1),
                    transfer_id           TEXT NOT NULL UNIQUE,
                    destination_user_id   TEXT NOT NULL,
                    claimed_at            REAL NOT NULL
                )
            """)
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS account_transfer_receipts (
                    transfer_id   TEXT PRIMARY KEY NOT NULL,
                    source_kind   TEXT NOT NULL,
                    completed_at  REAL NOT NULL
                )
            """)
        }

        return m
    }
}
