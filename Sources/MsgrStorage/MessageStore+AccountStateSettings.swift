import Foundation
import GRDB
import MsgrCore

/// The account-level kinds of the account-state apply (MSGR-7.5-IOS): blocks, chat folders and the account-wide
/// privacy toggles, each last-writer-wins under its own key (`AccountStateVersions`), inside `MessageStore.apply`'s
/// transaction. Nothing here logs.
extension MessageStore {
    /// A block change for `peer`. Blocking a peer this device has no chat with records it as a hidden, blocked request
    /// (exactly what the launch reconcile would do with the server's list); unblocking one it has no chat with changes
    /// nothing.
    static func applyBlock(peer: String, blocked: Bool, timestamp: Int64, db: Database) throws -> Bool {
        guard let aci = UUID(uuidString: peer)?.uuidString.lowercased() else { return false }
        let existing = try directConversation(db, of: aci)
        guard existing != nil || blocked,
              try AccountStateVersions.accept(
                  db,
                  key: AccountStateVersions.blockKey(aci: aci),
                  timestamp: timestamp,
                  value: blocked ? "1" : "0"
              )
        else { return false }
        if let existing {
            try db.execute(sql: "UPDATE conversations SET blocked = ? WHERE id = ?", arguments: [blocked, existing])
        } else {
            try db.execute(
                sql: """
                INSERT INTO conversations (id, kind, recipient_aci, request_state, blocked)
                VALUES (?, 'direct', ?, 'pending', 1)
                """,
                arguments: [UUID().uuidString.lowercased(), aci]
            )
        }
        return true
    }

    /// The account's folders as a whole: when the change wins, every folder is replaced by `folders` (positions 0 …
    /// n-1 in array order, a known folder keeping its creation time) and every held conversation is filed exactly as
    /// listed — a direct chat by its peer, a group by its group id; one not listed is in no folder. Listed members this
    /// device does not hold are skipped (no chat is created). An invalid list (`AccountStateStore.isValid`) changes
    /// nothing.
    static func applyFolders(_ received: [SyncedFolder], timestamp: Int64, db: Database) throws -> Bool {
        // Members sorted and normalized: the canonical form this device's own publisher reads back (no echo).
        let folders = received.map(AccountStateStore.canonicalFolder)
        guard AccountStateStore.isValid(folders),
              try AccountStateVersions.accept(
                  db,
                  key: AccountStateVersions.foldersKey,
                  timestamp: timestamp,
                  value: AccountStateVersions.canonical(folders)
              )
        else { return false }
        var createdAt: [String: Int64] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT id, created_at FROM folders") {
            createdAt[row["id"]] = row["created_at"]
        }
        try db.execute(sql: "UPDATE conversations SET folder = NULL WHERE folder IS NOT NULL")
        try db.execute(sql: "DELETE FROM folders")
        for (position, folder) in folders.enumerated() {
            try db.execute(
                sql: "INSERT INTO folders (id, name, position, created_at) VALUES (?, ?, ?, ?)",
                arguments: [folder.id, folder.name, position, createdAt[folder.id] ?? timestamp]
            )
            let acis = folder.memberAcis
            if !acis.isEmpty {
                var arguments: StatementArguments = [folder.id]
                arguments += StatementArguments(acis)
                try db.execute(
                    sql: """
                    UPDATE conversations SET folder = ?
                    WHERE kind = 'direct' AND recipient_aci IN (\(placeholders(acis.count)))
                    """,
                    arguments: arguments
                )
            }
            if !folder.memberGroupIds.isEmpty {
                var arguments: StatementArguments = [folder.id]
                arguments += StatementArguments(folder.memberGroupIds)
                try db.execute(
                    sql: """
                    UPDATE conversations SET folder = ?
                    WHERE id IN (SELECT conversation_id FROM groups WHERE id IN (\(
                        placeholders(folder.memberGroupIds.count)
                    )))
                    """,
                    arguments: arguments
                )
            }
        }
        return true
    }

    /// The account-wide privacy toggles; this device's own settings (App lock, Block screenshots, Always relay calls,
    /// number visibility, discoverability) are never touched.
    static func applyPrivacy(_ received: SyncedPrivacy, timestamp: Int64, db: Database) throws -> Bool {
        guard received.defaultTimerSeconds >= 0 else { return false }
        // Stored exactly as this device would read it back, so its own publisher sees no change to echo.
        let privacy = SyncedPrivacy(
            readReceipts: received.readReceipts,
            typingIndicators: received.typingIndicators,
            linkPreviews: received.linkPreviews,
            defaultTimerSeconds: DisappearingTimer.normalized(received.defaultTimerSeconds)
        )
        guard
            try AccountStateVersions.accept(
                db,
                key: AccountStateVersions.privacyKey,
                timestamp: timestamp,
                value: AccountStateVersions.canonical(privacy)
            )
        else { return false }
        try db.execute(
            sql: """
            UPDATE preferences SET read_receipts = ?, typing_indicators = ?, link_previews = ?,
                default_timer_seconds = ?
            WHERE id = 1
            """,
            arguments: [
                privacy.readReceipts,
                privacy.typingIndicators,
                privacy.linkPreviews,
                privacy.defaultTimerSeconds,
            ]
        )
        return true
    }
}
