import Foundation
import GRDB
import MsgrCore

public extension GroupStore {
    /// MSGR-33.17-IOS: saves a REFRESHED group (`GroupManager.refresh`) and, in the same transaction, adds the one
    /// system row when the fetched `blockScreenshotters` differs from the stored one. The comparison and the save share
    /// one write, so two refreshes can never both see the old value.
    ///
    /// Only an admin may change the flag (the relay answers 403 to anyone else) and the relay's GET carries no actor,
    /// so the row names the actor only where the change can be attributed: when `ownAci` is the group's ONLY admin in
    /// both the stored and the fetched roster, nobody but this account can have made it, and the row is the admin's
    /// "You required screenshot blocking" / "You stopped requiring screenshot blocking" (outgoing) — so an admin's
    /// OTHER devices show the "You …" row too, never the group form. Otherwise it is "Screenshot blocking is now
    /// required in this group" / "... is no longer required in this group" (incoming) — which the admin's own-device
    /// copy (`applyOwnScreenshotChange`) rewrites into the "You …" row when it arrives after this fetch.
    ///
    /// A group that is not stored yet, or whose stored copy is an unconfirmed placeholder, establishes its baseline
    /// silently (a member joining a group that already requires blocking sees no row). The row is untyped
    /// (`system_type` nil), so no notification lookup selects it. Returns the row's id, or nil when none was written.
    @discardableResult
    func saveRefreshed(
        _ record: GroupRecord,
        ownAci: String,
        rowTimestamp: Int64
    ) throws(MsgrStorageError) -> String? {
        try write { db in
            let stored = try Row.fetchOne(
                db,
                sql: "SELECT block_screenshotters, server_confirmed FROM groups WHERE id = ?",
                arguments: [record.id]
            )
            let storedAdmins = try String.fetchAll(
                db,
                sql: "SELECT aci FROM group_members WHERE group_id = ? AND role = ?",
                arguments: [record.id, GroupRole.admin.rawValue]
            )
            let conversationID = try Self.save(record, db: db)
            guard let stored,
                  (stored["server_confirmed"] as Bool?) ?? false,
                  ((stored["block_screenshotters"] as Bool?) ?? false) != record.blockScreenshotters
            else { return nil }
            // MSGR-11.263-IOS: declined — a relay-only flag change is still attributed to this account when it is the
            // ONLY admin on both rosters. MSGR-33.17-IOS AC3 needs the "You …" row on the admin's other devices, and
            // the authenticated own-device sync cannot cover every such change: only the primary device syncs
            // (`otherOwnDevices` is empty elsewhere), so a sole admin's change from a linked iPad, or a failed
            // best-effort sync, would lose the attribution. The relay accepts the flag only in an admin's PATCH (403
            // otherwise), so with this account the only admin on both rosters it is the only legitimate actor, and the
            // change is never silent: a flip always writes a row. A relay that forges the flag is already trusted for
            // the flag value itself.
            let own = ownAci.lowercased()
            let fetchedAdmins = record.members.filter { $0.role == .admin }.map { $0.aci.lowercased() }
            let ownChange = storedAdmins.map { $0.lowercased() } == [own] && fetchedAdmins == [own]
            let id = UUID().uuidString.lowercased()
            try MessageStore.insert(
                db,
                NewMessage(
                    id: id,
                    conversationID: conversationID,
                    timestamp: rowTimestamp,
                    body: ownChange
                        ? ScreenshotRequirementText.localChange(required: record.blockScreenshotters)
                        : ScreenshotRequirementText.groupChange(required: record.blockScreenshotters),
                    kind: .system,
                    direction: ownChange ? .outgoing : .incoming,
                    status: ownChange ? .sent : nil
                )
            )
            return id
        }
    }

    /// MSGR-33.17-IOS AC3(b): another own device's group `sentSync` of a `screenshotPolicy` — this account, an admin,
    /// changed group `groupID`'s flag to `on` there — applied inside the envelope's transaction (`db`). The sync names
    /// the actor the relay's GET cannot, so the admin's other devices show "You …" even beside another admin:
    /// - the stored flag differs: it is set to `on` and one outgoing "You required …" row is written at `timestamp`
    ///   (the refresh that follows then finds no difference, so no group-form row);
    /// - it already equals `on` because a refresh got here first and wrote the group form for this change: that row,
    ///   when it is the chat's latest requirement row, is rewritten into the "You …" row (outgoing, sent);
    /// - an unknown or unconfirmed group writes nothing (its first fetch is a silent baseline).
    /// MSGR-11.263-IOS: the copies of one group are ordered newest-stamp-wins (`AccountStateVersions`, ties toward
    /// "on", the fail-safe): a copy whose `timestamp` is not newer than the newest already applied changes nothing, so
    /// a late older "off" can neither lower the flag nor add a stale row. The stamp orders own-device copies among
    /// themselves only.
    /// The relay stays authoritative: the next refresh stores whatever it returns (and writes no stamp).
    static func applyOwnScreenshotChange(_ db: Database, groupID: String, on: Bool, timestamp: Int64) throws {
        guard let group = UUID(uuidString: groupID).map({ $0.uuidString.lowercased() }),
              let stored = try Row.fetchOne(
                  db,
                  sql: "SELECT conversation_id, block_screenshotters, server_confirmed FROM groups WHERE id = ?",
                  arguments: [group]
              ),
              (stored["server_confirmed"] as Bool?) ?? false,
              let conversationID = stored["conversation_id"] as String?,
              try isNewestOwnSync(db, group: group, on: on, timestamp: timestamp)
        else { return }
        let own = ScreenshotRequirementText.localChange(required: on)
        guard ((stored["block_screenshotters"] as Bool?) ?? false) == on else {
            try db.execute(sql: "UPDATE groups SET block_screenshotters = ? WHERE id = ?", arguments: [on, group])
            try MessageStore.insert(
                db,
                NewMessage(
                    id: UUID().uuidString.lowercased(),
                    conversationID: conversationID,
                    timestamp: timestamp,
                    body: own,
                    kind: .system,
                    direction: .outgoing,
                    status: .sent
                )
            )
            return
        }
        let texts = [true, false].flatMap {
            [ScreenshotRequirementText.groupChange(required: $0), ScreenshotRequirementText.localChange(required: $0)]
        }
        let latest = try Row.fetchOne(
            db,
            sql: """
            SELECT id, body FROM messages
            WHERE conversation_id = ? AND kind = 'system' AND system_type IS NULL AND body IN (?, ?, ?, ?)
            ORDER BY timestamp DESC, rowid DESC LIMIT 1
            """,
            arguments: StatementArguments([conversationID] + texts)
        )
        guard let latest,
              (latest["body"] as String?) == ScreenshotRequirementText.groupChange(required: on),
              let id = latest["id"] as String?
        else { return }
        try db.execute(
            sql: "UPDATE messages SET body = ?, direction = ?, status = ? WHERE id = ?",
            arguments: [own, MessageDirection.outgoing.rawValue, MessageStatus.sent.rawValue, id]
        )
    }

    /// Whether this own-device copy is the newest for `group`; when it is, its stamp is stored. An equal-stamp copy of
    /// the same value, or an older one, is not.
    private static func isNewestOwnSync(_ db: Database, group: String, on: Bool, timestamp: Int64) throws -> Bool {
        let key = AccountStateVersions.groupScreenshotKey(groupID: group)
        return try AccountStateVersions.accept(db, key: key, timestamp: timestamp, value: on ? "1" : "0")
    }
}
