import Foundation
import GRDB
import MsgrCore

/// Everything the phone hands a newly linked device as its initial state (MSGR-7.4-IOS,
/// docs/linked-initial-state.md), read from the production tables in ONE read transaction so the parts always agree.
///
/// It is a CLOSED inventory: only what is listed here exists. It deliberately has no field for message history, a
/// recovery key or backup state, the identity key, a registration-lock state, per-device settings (app lock, screenshot
/// blocking, call relaying, notification previews, unread counts, drafts, folders) or desktop address-book data.
public struct LinkedStateInventory: Equatable, Sendable {
    /// One known peer: a contact-discovery match (number HASHES only, never a number) and/or a peer whose profile key
    /// this phone holds.
    public struct Contact: Equatable, Sendable {
        /// Lowercase UUID; the merge key.
        public let aci: String
        /// The base64 HMAC-SHA256 hashes discovery matched for this aci, sorted (empty when not discovered).
        public let numberHashes: [String]
        /// The 32-byte profile key the peer shared, or nil.
        public let profileKey: Data?
        /// The validated username this phone used to reach the peer, or nil.
        public let username: String?
    }

    /// One conversation-list row's account-level metadata.
    public struct Conversation: Equatable, Sendable {
        /// The local conversation id; the merge key.
        public let id: String
        public let kind: ConversationKind
        /// The peer of a direct conversation, else nil.
        public let recipientAci: String?
        /// The group of a group conversation, else nil.
        public let groupId: String?
        public let title: String?
        /// The disappearing-message timer in seconds, 0 = off.
        public let timerSeconds: Int
        public let pinned: Bool
        public let blocked: Bool
        public let requestState: ConversationRequestState
    }

    /// The account-synced settings (never a per-device one).
    public struct Settings: Equatable, Sendable {
        public let readReceipts: Bool
        public let typingIndicators: Bool
        public let linkPreviews: Bool
        public let defaultTimerSeconds: Int
        public let numberVisibility: NumberVisibility
        public let findByNumber: FindByNumber
        public let username: String?
    }

    public let contacts: [Contact]
    /// Only groups this account is an authorized member of: `membership = member`, confirmed by the server and holding
    /// a key — never a placeholder an unverified sender seeded, a left group or a pending join.
    public let groups: [GroupRecord]
    /// Every conversation except a group one whose group is not in `groups`.
    public let conversations: [Conversation]
    public let settings: Settings
}

/// Reads `LinkedStateInventory` over the encrypted database (MSGR-7.4-IOS). Read-only; nothing here logs; errors are
/// payload-free `MsgrStorageError`s.
public final class LinkedStateInventoryStore: Sendable {
    private let database: MsgrDatabase

    public init(database: MsgrDatabase) {
        self.database = database
    }

    /// The inventory, read in one transaction. `.readFailed` when the database cannot be read, `.corruptRecord` when
    /// a row does not hold what its columns promise (it is never guessed).
    public func read() throws(MsgrStorageError) -> LinkedStateInventory {
        do {
            return try database.queue.read { db in
                let groups = try Self.groups(db)
                let groupIDs = Set(groups.map(\.id))
                return try LinkedStateInventory(
                    contacts: Self.contacts(db),
                    groups: groups,
                    conversations: Self.conversations(db).filter { conversation in
                        conversation.kind != .group || conversation.groupId.map(groupIDs.contains) == true
                    },
                    settings: Self.settings(db)
                )
            }
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .readFailed
        }
    }

    private static func contacts(_ db: Database) throws -> [LinkedStateInventory.Contact] {
        var hashes: [String: [String]] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT number_hash, aci FROM discovered_contacts") {
            hashes[row["aci"], default: []].append(row["number_hash"])
        }
        var profiles: [String: (key: Data?, username: String?)] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT aci, profile_key, username FROM peer_profiles") {
            profiles[row["aci"]] = (row["profile_key"], row["username"])
        }
        let acis = Set(hashes.keys).union(profiles.keys).compactMap { raw -> String? in
            guard let uuid = UUID(uuidString: raw), uuid.uuidString.lowercased() == raw else { return nil }
            return raw
        }
        return acis.sorted().map { aci in
            LinkedStateInventory.Contact(
                aci: aci,
                numberHashes: (hashes[aci] ?? []).sorted(),
                profileKey: profiles[aci]?.key,
                username: profiles[aci]?.username
            )
        }
    }

    private static func groups(_ db: Database) throws -> [GroupRecord] {
        let ids = try String.fetchAll(
            db,
            sql: """
            SELECT id FROM groups
            WHERE membership = 'member' AND server_confirmed = 1 AND group_key IS NOT NULL
            ORDER BY id
            """
        )
        return try ids.compactMap { id in try GroupStore.fetch(db, sql: "g.id = ?", argument: id) }
    }

    /// A direct conversation's title as it may leave the phone: nil when it is only the address-book name of the
    /// contact the user picked (MSGR-2.12-IOS, `peer_profiles.contact_name`) — that name is local-only and never
    /// exported. A title the profile name or username resolves to (`DisplayNameRule` without the contact name) is kept.
    private static func exportableTitle(_ row: Row) -> String? {
        let title: String? = row["title"]
        guard let title, let contactName = row["peer_contact_name"] as String?, title == contactName else {
            return title
        }
        let shared = DisplayNameRule.resolve(profileName: row["peer_name"], username: row["peer_username"])
        return shared == title ? title : nil
    }

    private static func conversations(_ db: Database) throws -> [LinkedStateInventory.Conversation] {
        try Row.fetchAll(
            db,
            sql: """
            SELECT c.id, c.kind, c.recipient_aci, c.title, c.timer_seconds, c.pinned, c.blocked, c.request_state,
                g.id AS group_id, p.name AS peer_name, p.username AS peer_username,
                p.contact_name AS peer_contact_name
            FROM conversations c LEFT JOIN groups g ON g.conversation_id = c.id
                LEFT JOIN peer_profiles p ON c.kind = 'direct' AND p.aci = c.recipient_aci
            ORDER BY c.id
            """
        ).map { row in
            guard let kind = ConversationKind(rawValue: row["kind"]),
                  let state = ConversationRequestState(rawValue: row["request_state"])
            else { throw MsgrStorageError.corruptRecord }
            let timer: Int? = row["timer_seconds"]
            return LinkedStateInventory.Conversation(
                id: row["id"],
                kind: kind,
                recipientAci: kind == .direct ? row["recipient_aci"] : nil,
                groupId: kind == .group ? row["group_id"] : nil,
                title: exportableTitle(row),
                timerSeconds: timer ?? 0,
                pinned: row["pinned"],
                blocked: row["blocked"],
                requestState: state
            )
        }
    }

    private static func settings(_ db: Database) throws -> LinkedStateInventory.Settings {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM preferences WHERE id = 1"),
              let readReceipts = row["read_receipts"] as Bool?,
              let typingIndicators = row["typing_indicators"] as Bool?,
              let linkPreviews = row["link_previews"] as Bool?,
              let defaultTimer = row["default_timer_seconds"] as Int?, defaultTimer >= 0,
              let visibility = (row["number_visibility"] as String?).flatMap(NumberVisibility.init(rawValue:)),
              let findByNumber = (row["find_by_number"] as String?).flatMap(FindByNumber.init(rawValue:))
        else { throw MsgrStorageError.corruptRecord }
        return LinkedStateInventory.Settings(
            readReceipts: readReceipts,
            typingIndicators: typingIndicators,
            linkPreviews: linkPreviews,
            defaultTimerSeconds: defaultTimer,
            numberVisibility: visibility,
            findByNumber: findByNumber,
            username: row["username"]
        )
    }
}
