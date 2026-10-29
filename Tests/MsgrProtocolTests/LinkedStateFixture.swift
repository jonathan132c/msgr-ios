import Foundation
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.4-IOS: one fixed account state written through the PRODUCTION stores into a real encrypted database, plus
/// everything that must NOT reach a linked device (message history, the own profile key, backup / recovery state,
/// per-device settings, local-only display names, a placeholder group and a left group).
enum LinkedStateFixture {
    static let alice = "11111111-1111-4111-8111-111111111111"
    static let bob = "22222222-2222-4222-8222-222222222222"
    static let cara = "33333333-3333-4333-8333-333333333333"
    static let groupID = "44444444-4444-4444-8444-444444444444"
    static let placeholderGroupID = "55555555-5555-4555-8555-555555555555"
    static let leftGroupID = "66666666-6666-4666-8666-666666666666"
    static let inviteLinkID = "0123456789abcdef0123456789abcdef"

    static let aliceHashes = ["aGFzaC1hbGljZS0x", "aGFzaC1hbGljZS0y"]
    static let bobHash = "aGFzaC1ib2I="
    static let aliceProfileKey = Data(repeating: 0xA1, count: 32)
    static let groupKey = Data(repeating: 0x6B, count: 32)
    static let placeholderKey = Data(repeating: 0x70, count: 32)

    /// What must never appear in a snapshot (or a relay request / log): history, own key, local-only names.
    static let historyBody = "a message body that is history and never leaves"
    static let ownProfileKey = Data(repeating: 0x0C, count: 32)
    static let localOnlyMemberName = "Bobby local-only display name"
    static let placeholderName = "placeholder group a stranger seeded"
    static let leftGroupName = "a group this account left"

    /// The seeded secrets a relay request, a captured log or an exclusion scan must not contain.
    static var secrets: [Data] {
        [
            groupKey, aliceProfileKey, Data(groupKey.base64EncodedString().utf8),
            Data(aliceProfileKey.base64EncodedString().utf8), Data("Book club".utf8), Data("Alice Liddell".utf8),
            Data(aliceHashes[0].utf8), Data(bobHash.utf8), Data("phone.42".utf8),
        ]
    }

    /// Writes the fixed state for an account whose own aci is `ownAci`.
    static func seed(_ database: MsgrDatabase, ownAci: String) throws {
        try DiscoveredContactStore(database: database).replaceMatches(
            aliceHashes.map { DiscoveredMatch(numberHash: $0, aci: alice) }
                + [DiscoveredMatch(numberHash: bobHash, aci: bob)],
            now: 1
        )
        let peers = PeerProfileStore(database: database)
        try peers.learnProfileKey(aci: alice, key: aliceProfileKey)
        try peers.rememberUsername(aci: cara, username: XCTUnwrap(Username("cara.07")))
        let conversations = ConversationStore(database: database)
        try conversations.ensureNoteToSelf()
        try conversations.insertConversation(NewConversation(
            id: "conv-alice", kind: .direct, title: "Alice Liddell", recipientAci: alice, unreadCount: 4,
            pinned: true, draft: "an unsent draft", timerSeconds: 3600
        ))
        try conversations.insertConversation(NewConversation(
            id: "conv-cara", kind: .direct, title: nil, recipientAci: cara, isMessageRequest: true, timerSeconds: 0
        ))
        try conversations.setBlocked(true, conversationID: "conv-cara")
        try conversations.insertMessage(NewMessage(
            id: "m-history", conversationID: "conv-alice", timestamp: 5, body: historyBody
        ))
        try seedGroups(database, ownAci: ownAci)
        try seedSettings(database)
    }

    private static func seedGroups(_ database: MsgrDatabase, ownAci: String) throws {
        let groups = GroupStore(database: database)
        try groups.save(GroupRecord(
            id: groupID, key: groupKey, revision: 3, name: "Book club", description: "Tuesdays",
            timerSeconds: 86400, inviteLinkId: inviteLinkID, inviteLinkApproval: true,
            members: [
                GroupMember(aci: ownAci, role: .admin),
                GroupMember(aci: bob, role: .member, displayName: localOnlyMemberName, label: "Floor 3 rep"),
            ]
        ), conversationID: "conv-group")
        try groups.save(GroupRecord(
            id: placeholderGroupID, key: placeholderKey, revision: 0, name: placeholderName,
            members: [GroupMember(aci: cara, role: .admin)], serverConfirmed: false
        ), conversationID: "conv-placeholder")
        try groups.save(GroupRecord(
            id: leftGroupID, key: placeholderKey, revision: 9, name: leftGroupName, membership: .left
        ), conversationID: "conv-left")
    }

    private static func seedSettings(_ database: MsgrDatabase) throws {
        let preferences = PreferencesStore(database: database)
        try preferences.write(PrivacyPreferences(
            readReceipts: false, typingIndicators: true, numberVisibility: .myContacts, appLock: true,
            blockScreenshots: false, alwaysRelayCalls: true, registrationLockOn: true, findByNumber: .nobody,
            defaultTimerSeconds: 604_800, linkPreviews: false
        ))
        try preferences.writeUsername(XCTUnwrap(Username("phone.42")))
        try preferences.writeMessagePreviews(false)
        try preferences.writeBackupSetup(StoredBackupSetup(state: .pendingFirstBackup, tierIntent: .paid))
        try ProfileStore(database: database).ensureLocalProfileKey { ownProfileKey }
    }

    /// The snapshot `seed` must produce, written out by hand from the seed (never from the builder).
    static func expected(ownAci: String) -> LinkedStateSnapshot {
        LinkedStateSnapshot(
            contacts: [
                .init(aci: alice, numberHashes: aliceHashes.sorted(), profileKey: aliceProfileKey, username: nil),
                .init(aci: bob, numberHashes: [bobHash], profileKey: nil, username: nil),
                .init(aci: cara, numberHashes: [], profileKey: nil, username: "cara.07"),
            ],
            groups: [
                .init(
                    groupId: groupID, key: groupKey, revision: 3, name: "Book club", description: "Tuesdays",
                    timerSeconds: 86400,
                    permissions: .init(
                        addMembers: "members",
                        editInfo: "admins",
                        pinMessages: "admins",
                        sendMessages: "members"
                    ),
                    inviteLinkId: inviteLinkID, inviteLinkApproval: true,
                    members: [.init(aci: ownAci, role: "admin"), .init(aci: bob, role: "member")]
                ),
            ],
            conversations: expectedConversations,
            settings: .init(
                readReceipts: false, typingIndicators: true, linkPreviews: false, defaultTimerSeconds: 604_800,
                numberVisibility: "myContacts", findByNumber: "nobody", username: "phone.42"
            )
        )
    }

    /// The seed's conversations without the placeholder's and the left group's.
    private static var expectedConversations: [LinkedStateSnapshot.Conversation] {
        [
            .init(
                id: "conv-alice",
                kind: "direct",
                recipientAci: alice,
                groupId: nil,
                title: "Alice Liddell",
                timerSeconds: 3600,
                pinned: true,
                blocked: false,
                requestState: "accepted"
            ),
            .init(
                id: "conv-cara",
                kind: "direct",
                recipientAci: cara,
                groupId: nil,
                title: nil,
                timerSeconds: 0,
                pinned: false,
                blocked: true,
                requestState: "pending"
            ),
            .init(
                id: "conv-group",
                kind: "group",
                recipientAci: nil,
                groupId: groupID,
                title: "Book club",
                timerSeconds: 86400,
                pinned: false,
                blocked: false,
                requestState: "accepted"
            ),
            .init(
                id: ConversationStore.noteToSelfID,
                kind: "noteToSelf",
                recipientAci: nil,
                groupId: nil,
                title: ConversationStore.noteToSelfTitle,
                timerSeconds: 0,
                pinned: true,
                blocked: false,
                requestState: "accepted"
            ),
        ]
    }
}
