import Foundation
import GRDB
import LibSignalClient
import MsgrCore

/// The screenshot requirement of a chat (MSGR-33.10-IOS, docs/content-schema.md "Screenshot policy").
///
/// Invariants:
/// - This file is the ONLY writer of the four `conversations.{own,peer}_screenshot_requirement[_at]` columns
///   (`GroupStore` is the only writer of `groups.block_screenshotters`).
/// - Per chat and per DIRECTION the newest `timestamp` wins: an equal or older document changes nothing. The peer's
///   documents (and a text that re-teaches the requirement) only ever move the PEER column; another own device's
///   `sentSync` only ever moves the OWN column — so nothing one side sends can clear the other's requirement.
/// - A policy document writes no notification, conversation, message request or unread count; the only row it writes is
///   the part 6 system row of MSGR-33.17-IOS ("Mara requires screenshot blocking"), untyped (so nothing announces it),
///   inserted in the same transaction and only when the stored value CHANGES. One from an aci with no conversation
///   here records only its guid.
/// - The lock predicate (`isScreenshotLocked`) fails CLOSED: a requirement that applies with an unreadable (or missing)
///   Block screenshots preference, or a read that throws, counts as locked.
public extension MessageStore {
    // MARK: - Local toggle

    /// This device turned this account's requirement of `conversationID`'s peer `on` or off at `timestamp` (ms-epoch).
    /// A local toggle always takes effect: the stored stamp is `timestamp`, or one millisecond past the stored one when
    /// that would not be newer (a clock behind its own earlier toggle). Returns the stamp the document must carry, so
    /// the peer and this account's other devices agree with what is stored here.
    @discardableResult
    func setOwnScreenshotRequirement(
        conversationID: String,
        on: Bool,
        timestamp: Int64
    ) throws(MsgrStorageError) -> Int64 {
        try write { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT COALESCE(own_screenshot_requirement_at, 0) AS stamp FROM conversations WHERE id = ?",
                arguments: [conversationID]
            ) else { throw MsgrStorageError.conversationNotFound }
            let effective = max(timestamp, (row["stamp"] as Int64) + 1)
            let was = try Bool.fetchOne(
                db,
                sql: "SELECT own_screenshot_requirement FROM conversations WHERE id = ?",
                arguments: [conversationID]
            ) ?? false
            try db.execute(
                sql: """
                UPDATE conversations SET own_screenshot_requirement = ?, own_screenshot_requirement_at = ?
                WHERE id = ?
                """,
                arguments: [on, effective, conversationID]
            )
            if was != on {
                // MSGR-33.17-IOS: "You required screenshot blocking", only when the value flips.
                try Self.insert(
                    db,
                    NewMessage(
                        id: UUID().uuidString.lowercased(),
                        conversationID: conversationID,
                        timestamp: effective,
                        body: ScreenshotRequirementText.localChange(required: on),
                        kind: .system,
                        direction: .outgoing,
                        status: .sent
                    )
                )
            }
            return effective
        }
    }

    /// This account's own requirement of `conversationID`'s peer (false for an unknown conversation).
    func ownScreenshotRequirement(conversationID: String) throws(MsgrStorageError) -> Bool {
        try read { db in
            try Bool.fetchOne(
                db,
                sql: "SELECT own_screenshot_requirement FROM conversations WHERE id = ?",
                arguments: [conversationID]
            ) ?? false
        }
    }

    /// The peer's requirement of this device in `conversationID` (false for an unknown conversation).
    func peerScreenshotRequirement(conversationID: String) throws(MsgrStorageError) -> Bool {
        try read { db in
            try Bool.fetchOne(
                db,
                sql: "SELECT peer_screenshot_requirement FROM conversations WHERE id = ?",
                arguments: [conversationID]
            ) ?? false
        }
    }

    // MARK: - Receive

    /// Applies a peer's `screenshotPolicy` inside the envelope's protocol transaction (`context`): records `guid`,
    /// then moves the PEER requirement of the direct conversation with `peerAci` when `timestamp` is newer than the
    /// stored one, and, when that changes the stored value, adds the "<Name> requires screenshot blocking" system row
    /// (MSGR-33.17-IOS). Writes nothing else; an aci with no conversation records only the guid.
    @discardableResult
    func applyScreenshotPolicy(
        peerAci: String,
        on: Bool,
        timestamp: Int64,
        guid: String,
        receivedAt: Int64,
        context: StoreContext = NullContext()
    ) throws(MsgrStorageError) -> IncomingApplyOutcome {
        let policy = PolicyApplication(
            peerAci: peerAci, on: on, timestamp: timestamp, guid: guid, receivedAt: receivedAt, direction: .peer
        )
        return try applyPolicy(policy, context: context)
    }

    /// Applies another own device's `sentSync` of a `screenshotPolicy` to `destinationAci`: the OWN requirement of that
    /// chat moves when `timestamp` is newer; otherwise as `applyScreenshotPolicy` (its row reads "You required …").
    @discardableResult
    func applyOwnScreenshotPolicySync(
        destinationAci: String,
        on: Bool,
        timestamp: Int64,
        guid: String,
        receivedAt: Int64,
        context: StoreContext = NullContext()
    ) throws(MsgrStorageError) -> IncomingApplyOutcome {
        let policy = PolicyApplication(
            peerAci: destinationAci, on: on, timestamp: timestamp, guid: guid, receivedAt: receivedAt, direction: .own
        )
        return try applyPolicy(policy, context: context)
    }

    // MARK: - Lock predicate

    /// Whether `conversationID` is locked on this device: the other side's requirement applies
    /// (`screenshotRequirementAppliesSQL`) while Block screenshots is off. Fails closed: a requirement that applies
    /// with an unreadable preference, or a read that throws, is locked. An unknown conversation is not.
    func isScreenshotLocked(conversationID: String) -> Bool {
        locked(where: "c.id = ?", argument: conversationID)
    }

    /// The same for the conversation holding `messageID` (the notification service's check, before any text is read).
    func isScreenshotLocked(messageID: String) -> Bool {
        locked(where: "c.id = (SELECT m.conversation_id FROM messages m WHERE m.id = ?)", argument: messageID)
    }
}

extension MessageStore {
    /// SQL for "the OTHER side's requirement applies to conversation `c`": the group's flag for a group, the peer's
    /// requirement for anything else. Shared by the conversation snapshot, the chat list and the lock predicate, so the
    /// header, the row and the notification can never disagree. Reading `groups` here also makes the live
    /// observations track the flag.
    static let screenshotRequirementAppliesSQL = """
    (CASE c.kind
        WHEN 'group' THEN COALESCE((SELECT g.block_screenshotters FROM groups g WHERE g.conversation_id = c.id), 0)
        ELSE c.peer_screenshot_requirement
    END)
    """

    /// SQL for "conversation `c` is locked on this device": the other side's requirement applies while Block
    /// screenshots is not stored on (a missing preference row reads as off — fail closed). The in-app banner and the
    /// reaction notification use it to produce nothing at all for a locked chat (they would name the chat / reactor).
    static let screenshotLockedSQL = """
    (\(screenshotRequirementAppliesSQL)
        AND COALESCE((SELECT p.block_screenshots FROM preferences p WHERE p.id = 1), 0) = 0)
    """

    /// The chat list's two columns (`c` = the conversation): whether the requirement applies, and whether the row is
    /// locked now. `screenshot_locked` is what makes search match a locked chat by title only.
    static let screenshotListColumnsSQL = """
    \(screenshotRequirementAppliesSQL) AS screenshot_applies,
    \(screenshotLockedSQL) AS screenshot_locked
    """

    /// A text that carried `blockScreenshotters: true` re-teaches the PEER requirement at the text's `timestamp`, when
    /// newer, inside `apply`'s transaction. A text without the field never reaches here, so it never clears one. It
    /// writes no row: only a policy document announces a change (MSGR-33.17-IOS).
    static func raisePeerScreenshotRequirement(
        _ db: Database,
        conversationID: String,
        timestamp: Int64
    ) throws {
        _ = try moveRequirement(db, conversationID: conversationID, direction: .peer, on: true, timestamp: timestamp)
    }

    private enum PolicyDirection: String {
        case own
        case peer
    }

    /// One received policy and the direction it moves.
    private struct PolicyApplication {
        let peerAci: String
        let on: Bool
        let timestamp: Int64
        let guid: String
        let receivedAt: Int64
        let direction: PolicyDirection
    }

    private func applyPolicy(
        _ policy: PolicyApplication,
        context: StoreContext
    ) throws(MsgrStorageError) -> IncomingApplyOutcome {
        do {
            return try database.withProtocolDatabase(context: context) { db in
                try db.execute(
                    sql: "INSERT OR IGNORE INTO processed_envelopes (guid, processed_at) VALUES (?, ?)",
                    arguments: [policy.guid, policy.receivedAt]
                )
                guard db.changesCount > 0 else { return .duplicate }
                guard let aci = UUID(uuidString: policy.peerAci).map({ $0.uuidString.lowercased() }),
                      let conversationID = try Self.directConversation(db, of: aci)
                else { return .screenshotPolicyApplied }
                let changed = try Self.moveRequirement(
                    db,
                    conversationID: conversationID,
                    direction: policy.direction,
                    on: policy.on,
                    timestamp: policy.timestamp
                )
                if changed {
                    try Self.insertChangeRow(db, policy: policy, conversationID: conversationID)
                }
                return .screenshotPolicyApplied
            }
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }

    /// Moves `direction`'s column of `conversationID` to `on` when `timestamp` is strictly newer than its stamp, and
    /// answers whether the STORED VALUE changed: a newer document with the same boolean moves only the stamp.
    private static func moveRequirement(
        _ db: Database,
        conversationID: String,
        direction: PolicyDirection,
        on: Bool,
        timestamp: Int64
    ) throws -> Bool {
        let column = "\(direction.rawValue)_screenshot_requirement"
        let before = try Row.fetchOne(
            db,
            sql: "SELECT \(column) AS value FROM conversations WHERE id = ? AND kind = 'direct'",
            arguments: [conversationID]
        )
        try db.execute(
            sql: """
            UPDATE conversations SET \(column) = ?, \(column)_at = ?
            WHERE id = ? AND kind = 'direct' AND (\(column)_at IS NULL OR \(column)_at < ?)
            """,
            arguments: [on, timestamp, conversationID, timestamp]
        )
        guard let before, db.changesCount > 0 else { return false }
        return (before["value"] as Bool? ?? false) != on
    }

    /// MSGR-33.17-IOS: the one system row of a changed requirement. Untyped (`system_type` nil), so no notification
    /// lookup selects it, and no unread bump. A peer's reads "<Name> requires …" (the conversation's title, or
    /// "Unknown", never an aci); another own device's sync reads "You required …".
    private static func insertChangeRow(
        _ db: Database,
        policy: PolicyApplication,
        conversationID: String
    ) throws {
        switch policy.direction {
        case .peer:
            let title = try String.fetchOne(
                db,
                sql: "SELECT title FROM conversations WHERE id = ?",
                arguments: [conversationID]
            )
            let name = title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            try insert(
                db,
                NewMessage(
                    id: UUID().uuidString.lowercased(),
                    conversationID: conversationID,
                    timestamp: policy.timestamp,
                    body: ScreenshotRequirementText.remoteChange(name: name ?? "Unknown", required: policy.on),
                    kind: .system,
                    senderAci: policy.peerAci.lowercased(),
                    direction: .incoming,
                    guid: policy.guid
                )
            )
        case .own:
            try insert(
                db,
                NewMessage(
                    id: UUID().uuidString.lowercased(),
                    conversationID: conversationID,
                    timestamp: policy.timestamp,
                    body: ScreenshotRequirementText.localChange(required: policy.on),
                    kind: .system,
                    direction: .outgoing,
                    status: .sent
                )
            )
        }
    }

    private func locked(where condition: String, argument: String) -> Bool {
        do {
            // The requirement is read on its own: a chat the other side does not restrict is never locked, so an
            // unreadable preferences table cannot lock it (only its text is hidden by the preview gate).
            let appliesSQL = """
            SELECT \(Self.screenshotRequirementAppliesSQL) AS applies FROM conversations c WHERE \(condition)
            """
            let applies: Bool = try database.queue.read { db in
                let row = try Row.fetchOne(db, sql: appliesSQL, arguments: [argument])
                return (row?["applies"] as Bool?) ?? false
            }
            guard applies else { return false }
            // The requirement applies: a missing, mistyped or unreadable preference reads as not-blocking, so locked.
            let blocks: Bool = try database.queue.read { db in
                let row = try Row.fetchOne(db, sql: "SELECT block_screenshots AS blocks FROM preferences WHERE id = 1")
                return (row?["blocks"] as Bool?) ?? false
            }
            return !blocks
        } catch {
            return true
        }
    }
}
