import Foundation
import MsgrStorage

/// The `msgr-linked-initial-state-v1` document (MSGR-7.4-IOS, docs/linked-initial-state.md): the phone's contacts and
/// discovery matches, authorized groups, conversation-list metadata and account-synced settings, which a newly linked
/// device imports once. Its bytes travel only as `snapshotChunk` documents inside LibSignalClient `sync` envelopes.
///
/// Invariants:
/// - The schema is CLOSED: the types below are the whole document. None has a field that could hold message history,
///   a recovery key or backup state, the identity key, per-device appearance or settings, or address-book data
///   (names / numbers); MSGR-12.7-DESKTOP keeps desktop discovery separate.
/// - Encoding is canonical like every content document: UTF-8 JSON, keys sorted at every level, no whitespace, `/` not
///   escaped, absent optionals omitted (never `null`), `Data` as standard padded base64. Arrays are sorted by their
///   merge key (`contacts.aci`, `groups.groupId`, `conversations.id`; a group's members keep roster order), so the same
///   state is the same bytes.
/// - Merge keys are unique: a consumer that imports by them never creates a duplicate contact, group or conversation.
/// - Nothing here logs; `Failure` is payload-free.
public struct LinkedStateSnapshot: Codable, Equatable, Sendable {
    /// The one version this build writes and reads.
    public static let version = 1
    /// The contract name both clients pin.
    public static let schemaName = "msgr-linked-initial-state-v1"

    /// Why a snapshot could not be read. Payload-free: no case carries a key, an aci or a byte of the document.
    public enum Failure: Error, Equatable, Sendable {
        /// Not a v1 document, or a field is missing / mistyped / duplicated by merge key.
        case malformed
    }

    public struct Contact: Codable, Equatable, Sendable {
        public let aci: String
        public let numberHashes: [String]
        public let profileKey: Data?
        public let username: String?
    }

    public struct Permissions: Codable, Equatable, Sendable {
        public let addMembers: String
        public let editInfo: String
        public let pinMessages: String
        public let sendMessages: String
    }

    public struct Member: Codable, Equatable, Sendable {
        public let aci: String
        /// `admin` | `member` | `pending`.
        public let role: String
    }

    public struct Group: Codable, Equatable, Sendable {
        public let groupId: String
        /// The 32-byte group key.
        public let key: Data
        public let revision: Int
        public let name: String?
        public let description: String
        public let timerSeconds: Int
        public let permissions: Permissions
        public let inviteLinkId: String?
        public let inviteLinkApproval: Bool
        public let members: [Member]
    }

    public struct Conversation: Codable, Equatable, Sendable {
        public let id: String
        /// `direct` | `group` | `noteToSelf`.
        public let kind: String
        public let recipientAci: String?
        public let groupId: String?
        public let title: String?
        public let timerSeconds: Int
        public let pinned: Bool
        public let blocked: Bool
        /// `accepted` | `pending`.
        public let requestState: String
    }

    public struct Settings: Codable, Equatable, Sendable {
        public let readReceipts: Bool
        public let typingIndicators: Bool
        public let linkPreviews: Bool
        public let defaultTimerSeconds: Int
        /// `nobody` | `myContacts` | `everyone`.
        public let numberVisibility: String
        /// `everyone` | `nobody`.
        public let findByNumber: String
        public let username: String?
    }

    public let v: Int
    public let contacts: [Contact]
    public let groups: [Group]
    public let conversations: [Conversation]
    public let settings: Settings

    public init(contacts: [Contact], groups: [Group], conversations: [Conversation], settings: Settings) {
        v = Self.version
        self.contacts = contacts.sorted { $0.aci < $1.aci }
        self.groups = groups.sorted { $0.groupId < $1.groupId }
        self.conversations = conversations.sorted { $0.id < $1.id }
        self.settings = settings
    }

    /// The canonical bytes.
    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(self)
        } catch {
            // Strings, integers, booleans and Data always encode.
            preconditionFailure("a linked-state snapshot failed to encode")
        }
    }

    /// The snapshot `data` holds; `.malformed` for anything but a v1 document with unique merge keys.
    public static func decode(_ data: Data) throws(Failure) -> LinkedStateSnapshot {
        guard let snapshot = try? JSONDecoder().decode(LinkedStateSnapshot.self, from: data) else { throw .malformed }
        return try snapshot.validated()
    }

    /// This snapshot, if it is a v1 document with unique merge keys: the checks `decode` runs after the typed parse. A
    /// reader that does the typed parse itself (`LinkedInitialStateDecoder`, MSGR-11.255-IOS) runs them on its result.
    func validated() throws(Failure) -> LinkedStateSnapshot {
        guard v == Self.version,
              Set(contacts.map(\.aci)).count == contacts.count,
              Set(groups.map(\.groupId)).count == groups.count,
              Set(conversations.map(\.id)).count == conversations.count
        else { throw .malformed }
        return self
    }
}

public extension LinkedStateSnapshot {
    /// The snapshot of `inventory` (the production stores, `LinkedStateInventoryStore.read()`).
    init(_ inventory: LinkedStateInventory) {
        self.init(
            contacts: inventory.contacts.map {
                Contact(aci: $0.aci, numberHashes: $0.numberHashes, profileKey: $0.profileKey, username: $0.username)
            },
            groups: inventory.groups.compactMap(Self.group),
            conversations: inventory.conversations.map {
                Conversation(
                    id: $0.id,
                    kind: $0.kind.rawValue,
                    recipientAci: $0.recipientAci,
                    groupId: $0.groupId,
                    title: $0.title,
                    timerSeconds: $0.timerSeconds,
                    pinned: $0.pinned,
                    blocked: $0.blocked,
                    requestState: $0.requestState.rawValue
                )
            },
            settings: Settings(
                readReceipts: inventory.settings.readReceipts,
                typingIndicators: inventory.settings.typingIndicators,
                linkPreviews: inventory.settings.linkPreviews,
                defaultTimerSeconds: inventory.settings.defaultTimerSeconds,
                numberVisibility: inventory.settings.numberVisibility.rawValue,
                findByNumber: inventory.settings.findByNumber.rawValue,
                username: inventory.settings.username
            )
        )
    }

    /// One authorized group; nil without a key (the inventory already excludes those).
    private static func group(_ record: GroupRecord) -> Group? {
        guard let key = record.key else { return nil }
        return Group(
            groupId: record.id,
            key: key,
            revision: record.revision,
            name: record.name,
            description: record.description,
            timerSeconds: record.timerSeconds,
            permissions: Permissions(
                addMembers: record.permissions.addMembers.rawValue,
                editInfo: record.permissions.editInfo.rawValue,
                pinMessages: record.permissions.pinMessages.rawValue,
                sendMessages: record.permissions.sendMessages.rawValue
            ),
            inviteLinkId: record.inviteLinkId,
            inviteLinkApproval: record.inviteLinkApproval,
            members: record.members.map { Member(aci: $0.aci, role: $0.role.rawValue) }
        )
    }
}
