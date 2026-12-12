import Foundation
import GRDB
import MsgrCore

/// What a linked device imports from the phone's `msgr-linked-initial-state-v1` document (MSGR-32.13-IOS,
/// docs/linked-initial-state.md "Consumer"), as the WRITE side of `LinkedStateInventory`: the same closed inventory,
/// already validated by `MsgrProtocol`'s decoder. It has no field for message history, keys other than the profile and
/// group keys the document carries, or any per-device setting.
public struct LinkedStateImportData: Equatable, Sendable {
    /// One known peer: discovery hashes, a profile key and a username (never a number or a name).
    public struct Contact: Equatable, Sendable {
        public let aci: String
        public let numberHashes: [String]
        public let profileKey: Data?
        public let username: String?

        public init(aci: String, numberHashes: [String], profileKey: Data?, username: String?) {
            self.aci = aci
            self.numberHashes = numberHashes
            self.profileKey = profileKey
            self.username = username
        }
    }

    /// One conversation-list row's account-level metadata.
    public struct Conversation: Equatable, Sendable {
        public let id: String
        public let kind: ConversationKind
        public let recipientAci: String?
        public let groupId: String?
        /// Nil stays nil: a title is never invented here.
        public let title: String?
        public let timerSeconds: Int
        public let pinned: Bool
        public let blocked: Bool
        public let requestState: ConversationRequestState

        public init(
            id: String,
            kind: ConversationKind,
            recipientAci: String?,
            groupId: String?,
            title: String?,
            timerSeconds: Int,
            pinned: Bool,
            blocked: Bool,
            requestState: ConversationRequestState
        ) {
            self.id = id
            self.kind = kind
            self.recipientAci = recipientAci
            self.groupId = groupId
            self.title = title
            self.timerSeconds = timerSeconds
            self.pinned = pinned
            self.blocked = blocked
            self.requestState = requestState
        }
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

        public init(
            readReceipts: Bool,
            typingIndicators: Bool,
            linkPreviews: Bool,
            defaultTimerSeconds: Int,
            numberVisibility: NumberVisibility,
            findByNumber: FindByNumber,
            username: String?
        ) {
            self.readReceipts = readReceipts
            self.typingIndicators = typingIndicators
            self.linkPreviews = linkPreviews
            self.defaultTimerSeconds = defaultTimerSeconds
            self.numberVisibility = numberVisibility
            self.findByNumber = findByNumber
            self.username = username
        }
    }

    public let contacts: [Contact]
    /// Groups as the phone holds them (authorized member, server confirmed, 32-byte key, roster in order).
    public let groups: [GroupRecord]
    public let conversations: [Conversation]
    public let settings: Settings

    public init(contacts: [Contact], groups: [GroupRecord], conversations: [Conversation], settings: Settings) {
        self.contacts = contacts
        self.groups = groups
        self.conversations = conversations
        self.settings = settings
    }
}

/// Writes the linked-device initial state over the encrypted database (MSGR-32.13-IOS).
///
/// Invariants:
/// - ONE write transaction: contacts, groups, conversations, settings and the completion marker commit together or not
///   at all, so the marker is the proof the whole import landed. A throw anywhere rolls everything back.
/// - Merge by key, never duplicate: contacts by aci (discovery hashes by hash), groups by group id (a placeholder an
///   earlier envelope seeded is upgraded in place), conversations by id, a direct one first onto the existing
///   conversation with that `recipient_aci`, Note to Self onto `ConversationStore.noteToSelfID`. A replayed or later
///   snapshot merges again; the later one wins.
/// - A contact's profile key is stored so its name and avatar are fetched later (`PeerProfileStore`); a title absent
///   from the snapshot stays absent.
/// - The four account-wide privacy toggles go through the same last-writer-wins version store as MSGR-7.5-IOS's
///   account-state sync (`privacy`, stamped with the snapshot's timestamp), so this device never echoes them back, and
///   a newer change that already arrived is kept. The discoverability choice is stored as already synced, so no
///   `PUT /accounts/discoverability` follows. App lock, Block screenshots, message previews and in-app sounds are
///   per-device and never touched.
/// - Completion is the `initial-state` row of `account_state_versions` (no new table: the migration list stays as it
///   was), written last in the same transaction.
/// - Nothing here logs; errors are payload-free `MsgrStorageError`s.
public final class LinkedStateImportStore: Sendable {
    /// The `account_state_versions` key that records a completed import (`value` = the snapshot id).
    static let completionKey = "initial-state"

    private let database: MsgrDatabase

    public init(database: MsgrDatabase) {
        self.database = database
    }

    /// Whether an initial-state import ever committed on this installation.
    public func isInitialSyncComplete() throws(MsgrStorageError) -> Bool {
        do {
            return try database.queue.read { db in
                try AccountStateVersions.value(db, key: Self.completionKey) != nil
            }
        } catch {
            throw .readFailed
        }
    }

    /// Imports `data` and records `snapshotId` / `timestamp` as the completion marker, in one transaction.
    public func importInitialState(
        _ data: LinkedStateImportData,
        snapshotId: String,
        timestamp: Int64
    ) throws(MsgrStorageError) {
        do {
            try database.queue.write { db in
                try Self.writeContacts(data.contacts, timestamp: timestamp, db: db)
                try Self.writeGroups(data, db: db)
                try Self.writeConversations(data.conversations, db: db)
                try Self.writeSettings(data.settings, timestamp: timestamp, db: db)
                try db.execute(
                    sql: """
                    INSERT INTO account_state_versions (key, timestamp, value) VALUES (?, ?, ?)
                    ON CONFLICT (key) DO UPDATE SET timestamp = excluded.timestamp, value = excluded.value
                    """,
                    arguments: [Self.completionKey, timestamp, snapshotId]
                )
            }
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw .writeFailed
        }
    }

    // MARK: - Contacts

    private static func writeContacts(
        _ contacts: [LinkedStateImportData.Contact],
        timestamp: Int64,
        db: Database
    ) throws {
        for contact in contacts {
            guard let aci = UUID(uuidString: contact.aci)?.uuidString.lowercased() else {
                throw MsgrStorageError.corruptRecord
            }
            for hash in contact.numberHashes {
                try db.execute(
                    sql: """
                    INSERT INTO discovered_contacts (number_hash, aci, matched_at) VALUES (?, ?, ?)
                    ON CONFLICT (number_hash) DO UPDATE SET aci = excluded.aci, matched_at = excluded.matched_at
                    """,
                    arguments: [hash, aci, timestamp]
                )
            }
            if let key = contact.profileKey {
                _ = try PeerProfileStore.learnProfileKey(db, aci: aci, key: key)
            }
            if let raw = contact.username {
                guard let username = Username(raw), username.value == raw else { throw MsgrStorageError.corruptRecord }
                try PeerProfileStore.rememberUsername(db, aci: aci, username: username)
            }
        }
    }

    // MARK: - Groups

    private static func writeGroups(_ data: LinkedStateImportData, db: Database) throws {
        var conversationByGroup: [String: String] = [:]
        for conversation in data.conversations where conversation.kind == .group {
            if let groupId = conversation.groupId {
                conversationByGroup[groupId.lowercased()] = conversation.id
            }
        }
        for group in data.groups {
            var record = group
            record.membership = .member
            record.serverConfirmed = true
            guard record.key?.count == 32 else { throw MsgrStorageError.corruptRecord }
            _ = try GroupStore.save(record, db: db, newConversationID: conversationByGroup[record.id])
        }
    }

    // MARK: - Conversations

    private static func writeConversations(
        _ conversations: [LinkedStateImportData.Conversation],
        db: Database
    ) throws {
        for conversation in conversations {
            let timer = DisappearingTimer.normalized(max(conversation.timerSeconds, 0))
            let id = try targetID(for: conversation, db: db)
            if let id {
                try db.execute(
                    sql: """
                    UPDATE conversations SET pinned = ?, blocked = ?, request_state = ?,
                        timer_seconds = NULLIF(?, 0), title = COALESCE(?, title)
                    WHERE id = ?
                    """,
                    arguments: [
                        conversation.pinned, conversation.blocked, conversation.requestState.rawValue, timer,
                        conversation.title, id,
                    ]
                )
            } else {
                try db.execute(
                    sql: """
                    INSERT INTO conversations (
                        id, kind, recipient_aci, title, pinned, blocked, request_state, timer_seconds
                    ) VALUES (?, 'direct', ?, ?, ?, ?, ?, NULLIF(?, 0))
                    """,
                    arguments: [
                        conversation.id, conversation.recipientAci?.lowercased(), conversation.title,
                        conversation.pinned, conversation.blocked, conversation.requestState.rawValue, timer,
                    ]
                )
            }
        }
    }

    /// The id of the stored row `conversation` merges onto, or nil for a new direct conversation.
    private static func targetID(
        for conversation: LinkedStateImportData.Conversation,
        db: Database
    ) throws -> String? {
        switch conversation.kind {
        case .noteToSelf:
            try db.execute(
                sql: "INSERT OR IGNORE INTO conversations (id, kind, title, pinned) VALUES (?, 'noteToSelf', ?, 1)",
                arguments: [ConversationStore.noteToSelfID, ConversationStore.noteToSelfTitle]
            )
            return ConversationStore.noteToSelfID
        case .group:
            guard let groupId = conversation.groupId,
                  let id = try GroupStore.conversationID(db, groupID: groupId)
            else { throw MsgrStorageError.corruptRecord }
            return id
        case .direct:
            guard let aci = conversation.recipientAci?.lowercased() else { throw MsgrStorageError.corruptRecord }
            if let existing = try MessageStore.directConversation(db, of: aci) {
                return existing
            }
            // The id belongs to another conversation already: never overwrite what is not this peer's.
            if try MessageStore.conversationExists(db, conversation.id) {
                throw MsgrStorageError.corruptRecord
            }
            return nil
        }
    }

    // MARK: - Settings

    private static func writeSettings(
        _ settings: LinkedStateImportData.Settings,
        timestamp: Int64,
        db: Database
    ) throws {
        var username: String?
        if let raw = settings.username {
            guard let valid = Username(raw), valid.value == raw else { throw MsgrStorageError.corruptRecord }
            username = valid.value
        }
        _ = try MessageStore.applyPrivacy(
            SyncedPrivacy(
                readReceipts: settings.readReceipts,
                typingIndicators: settings.typingIndicators,
                linkPreviews: settings.linkPreviews,
                defaultTimerSeconds: settings.defaultTimerSeconds
            ),
            timestamp: timestamp,
            db: db
        )
        try db.execute(
            sql: """
            UPDATE preferences SET number_visibility = ?, find_by_number = ?, discoverability_chosen = 1,
                discoverability_synced = 1, username = ?
            WHERE id = 1
            """,
            arguments: [settings.numberVisibility.rawValue, settings.findByNumber.rawValue, username]
        )
        guard db.changesCount == 1 else { throw MsgrStorageError.corruptRecord }
    }
}
