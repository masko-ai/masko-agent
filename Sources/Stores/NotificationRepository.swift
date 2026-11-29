import Foundation
import GRDB

struct NotificationSnapshots {
    var pending: [NotificationMessage]
    var history: [NotificationMessage]
    var unread: Int
    var counts: NotificationCounts
}

final class NotificationRepository {
    private let db: DatabaseQueue

    init(db: DatabaseQueue) {
        self.db = db
    }

    func reconcileOrphanedPending() throws {
        try db.write { db in
            try db.execute(
                sql: """
                    UPDATE notifications
                       SET resolution='unknown',
                           is_active=0,
                           resolved_at=?,
                           is_read=1,
                           read_at=COALESCE(read_at, ?)
                     WHERE resolution='pending' AND archived_at IS NULL
                """,
                arguments: [Date(), Date()]
            )
        }
    }

    func activePendingRowsExcludingAsks() throws -> [NotificationMessage] {
        try db.read { db in
            try NotificationMessage
                .filter(NotificationMessage.Columns.resolution == ResolutionOutcome.pending.rawValue)
                .filter(NotificationMessage.Columns.archivedAt == nil)
                .filter(NotificationMessage.Columns.isActive == true)
                .filter(NotificationMessage.Columns.payloadType != PayloadType.ask)
                .fetchAll(db)
        }
    }

    func markAllAsRead() throws {
        try db.write { db in
            try db.execute(
                sql: "UPDATE notifications SET is_read=1, read_at=COALESCE(read_at, ?) WHERE is_read=0 AND archived_at IS NULL",
                arguments: [Date()]
            )
        }
    }

    func archiveResolvedRows() throws {
        try db.write { db in
            try db.execute(
                sql: "UPDATE notifications SET archived_at=? WHERE resolution != 'pending' AND archived_at IS NULL",
                arguments: [Date()]
            )
        }
    }

    func totalCount() -> Int {
        (try? db.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM notifications") ?? 0
        }) ?? 0
    }

    func latest() -> NotificationMessage? {
        try? db.read { db in
            try NotificationMessage
                .order(NotificationMessage.Columns.createdAt.desc)
                .limit(1)
                .fetchOne(db)
        }
    }

    func loadSnapshots(now: Date = Date()) throws -> NotificationSnapshots {
        try db.read { db in
            let pendingRows = try NotificationMessage.fetchAll(
                db,
                sql: """
                    SELECT * FROM notifications
                     WHERE resolution='pending' AND archived_at IS NULL
                       AND (snoozed_until IS NULL OR snoozed_until < ?)
                  ORDER BY CASE category
                             WHEN 'elicitation_dialog' THEN 1
                             WHEN 'permission_request' THEN 2
                             ELSE 3 END,
                           CASE priority
                             WHEN 'urgent' THEN 1 WHEN 'high' THEN 2
                             WHEN 'normal' THEN 3 ELSE 4 END,
                           created_at ASC
                """,
                arguments: [now]
            )

            let historyRows = try NotificationMessage.fetchAll(
                db,
                sql: """
                    SELECT * FROM notifications
                     WHERE archived_at IS NULL AND resolution != 'pending'
                  ORDER BY created_at DESC
                     LIMIT 50
                """
            )

            let unreadCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM notifications WHERE is_read=0 AND archived_at IS NULL"
            ) ?? 0

            let visiblePendingRows = pendingRows.filter { $0.payloadType != PayloadType.ask }
            return NotificationSnapshots(
                pending: visiblePendingRows,
                history: historyRows,
                unread: unreadCount,
                counts: try computeCounts(db, unread: unreadCount, pendingRows: visiblePendingRows)
            )
        }
    }

    func save(_ message: NotificationMessage) throws {
        try db.write { db in try message.upsert(db) }
    }

    func update(id: UUID, _ mutate: (inout NotificationMessage) -> Void) throws {
        try db.write { db in
            guard var row = try NotificationMessage.fetchOne(db, key: id) else {
                print("[NotificationRepository] update: row not found for id=\(id.uuidString.prefix(8))")
                return
            }
            mutate(&row)
            try row.update(db)
        }
    }

    private func computeCounts(
        _ db: Database,
        unread: Int,
        pendingRows: [NotificationMessage]
    ) throws -> NotificationCounts {
        var counts = NotificationCounts()
        counts.unread = unread
        counts.pendingTotal = pendingRows.count

        for row in pendingRows {
            if row.category == .permissionRequest { counts.activeRequests += 1 }
            if row.category == .elicitationDialog { counts.activeElicitations += 1 }
            counts.activeBySource[row.sourceId, default: 0] += 1
        }

        let unreadBySource = try Row.fetchAll(
            db,
            sql: """
                SELECT source_id, COUNT(*) AS c FROM notifications
                 WHERE is_read=0 AND archived_at IS NULL
              GROUP BY source_id
            """
        )
        for row in unreadBySource {
            let source: String = row["source_id"]
            let count: Int = row["c"]
            counts.unreadBySource[source] = count
        }

        return counts
    }
}
