import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-32.13-IOS: the write side of the linked-device initial state, over a real encrypted database — every merge
/// rule, the one-transaction guarantee, the last-writer-wins privacy stamp (no echo, no discoverability PUT) and the
/// per-device columns it must never touch.
final class LinkedStateImportStoreTests: XCTestCase {
    static let alice = "11111111-1111-4111-8111-111111111111"
    static let bob = "22222222-2222-4222-8222-222222222222"
    static let cara = "33333333-3333-4333-8333-333333333333"
    static let groupId = "44444444-4444-4444-8444-444444444444"
    static let own = "0a0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a"
    static let profileKey = Data(repeating: 0xA1, count: 32)

    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    override func tearDownWithError() throws {
        database = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The published vector's content as the write side takes it.
    static func vectorData() -> LinkedStateImportData {
        let group = GroupRecord(
            id: groupId,
            key: Data(repeating: 0x6B, count: 32),
            revision: 3,
            name: "Book club",
            description: "Tuesdays",
            timerSeconds: 86400,
            permissions: GroupPermissions(
                addMembers: .members, sendMessages: .members, editInfo: .admins, pinMessages: .admins
            ),
            inviteLinkId: "0123456789abcdef0123456789abcdef",
            inviteLinkApproval: true,
            members: [GroupMember(aci: own, role: .admin), GroupMember(aci: bob, role: .member)]
        )
        return LinkedStateImportData(
            contacts: [
                .init(
                    aci: alice, numberHashes: ["aGFzaC1hbGljZS0x", "aGFzaC1hbGljZS0y"], profileKey: profileKey,
                    username: nil
                ),
                .init(aci: bob, numberHashes: ["aGFzaC1ib2I="], profileKey: nil, username: nil),
                .init(aci: cara, numberHashes: [], profileKey: nil, username: "cara.07"),
            ],
            groups: [group],
            conversations: [
                .init(
                    id: "conv-alice", kind: .direct, recipientAci: alice, groupId: nil, title: "Alice Liddell",
                    timerSeconds: 3600, pinned: true, blocked: false, requestState: .accepted
                ),
                .init(
                    id: "conv-cara", kind: .direct, recipientAci: cara, groupId: nil, title: nil,
                    timerSeconds: 0, pinned: false, blocked: true, requestState: .pending
                ),
                .init(
                    id: "conv-group", kind: .group, recipientAci: nil, groupId: groupId, title: "Book club",
                    timerSeconds: 86400, pinned: false, blocked: false, requestState: .accepted
                ),
                .init(
                    id: "note-to-self", kind: .noteToSelf, recipientAci: nil, groupId: nil, title: "Note to Self",
                    timerSeconds: 0, pinned: true, blocked: false, requestState: .accepted
                ),
            ],
            settings: .init(
                readReceipts: false, typingIndicators: true, linkPreviews: false, defaultTimerSeconds: 604_800,
                numberVisibility: .myContacts, findByNumber: .nobody, username: "phone.42"
            )
        )
    }

    private func count(_ sql: String, _ arguments: StatementArguments = []) throws -> Int {
        let database = try XCTUnwrap(database)
        return try database.queue.read { db in try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0 }
    }

    private func rows(_ table: String, _ condition: String = "1 = 1", _ args: StatementArguments = []) throws -> Int {
        try count("SELECT count(*) FROM \(table) WHERE \(condition)", args)
    }

    private func importVector(snapshotId: String = "snap-1", timestamp: Int64 = 1_800_000_900_000) throws {
        let database = try XCTUnwrap(database)
        try LinkedStateImportStore(database: database)
            .importInitialState(Self.vectorData(), snapshotId: snapshotId, timestamp: timestamp)
    }

    // MARK: - Everything lands, once, with the completion marker

    func testImportWritesEveryRecordAndTheCompletionMarker() throws {
        let database = try XCTUnwrap(database)
        let store = LinkedStateImportStore(database: database)
        XCTAssertFalse(try store.isInitialSyncComplete(), "nothing is complete before an import")
        try importVector()

        XCTAssertTrue(try store.isInitialSyncComplete())
        XCTAssertEqual(try count("SELECT count(*) FROM discovered_contacts"), 3, "alice 2 hashes + bob 1")
        XCTAssertEqual(try count("SELECT count(*) FROM peer_profiles WHERE profile_key IS NOT NULL"), 1)
        XCTAssertEqual(try rows("peer_profiles", "aci = ? AND username = 'cara.07'", [Self.cara]), 1)
        XCTAssertEqual(try rows("groups", "server_confirmed = 1 AND revision = 3"), 1)
        XCTAssertEqual(try rows("group_members", "group_id = ?", [Self.groupId]), 2)
        XCTAssertEqual(try rows("conversations"), 4)
        XCTAssertEqual(try rows("conversations", "id = ?", [ConversationStore.noteToSelfID]), 1)
        XCTAssertEqual(try rows("conversations", "id = 'conv-group' AND title = 'Book club'"), 1)
        XCTAssertEqual(try rows("conversations", "id = 'conv-alice' AND pinned = 1 AND timer_seconds = 3600"), 1)
        XCTAssertEqual(
            try rows("conversations", "id = 'conv-cara' AND blocked = 1 AND request_state = 'pending'"), 1
        )
        XCTAssertEqual(try rows("conversations", "id = 'conv-cara' AND title IS NULL"), 1)
        let preferences = try PreferencesStore(database: database).read()
        XCTAssertFalse(preferences.readReceipts)
        XCTAssertTrue(preferences.typingIndicators)
        XCTAssertFalse(preferences.linkPreviews)
        XCTAssertEqual(preferences.defaultTimerSeconds, 604_800)
        XCTAssertEqual(preferences.numberVisibility, .myContacts)
        XCTAssertEqual(preferences.findByNumber, .nobody)
        XCTAssertEqual(try PreferencesStore(database: database).readUsername()?.value, "phone.42")
    }

    func testImportingTwiceMergesByKeyAndNeverDuplicates() throws {
        try importVector()
        try importVector(snapshotId: "snap-2", timestamp: 1_800_000_999_000)

        XCTAssertEqual(try count("SELECT count(*) FROM discovered_contacts"), 3)
        XCTAssertEqual(try rows("peer_profiles"), 2, "alice and cara; bob has neither key nor name")
        XCTAssertEqual(try count("SELECT count(*) FROM groups"), 1)
        XCTAssertEqual(try count("SELECT count(*) FROM group_members"), 2)
        XCTAssertEqual(try count("SELECT count(*) FROM conversations"), 4)
        XCTAssertEqual(try count("SELECT count(*) FROM account_state_versions WHERE key = 'initial-state'"), 1)
    }

    // MARK: - Merge rules

    func testADirectConversationAnIncomingMessageAlreadyCreatedStaysOneRow() throws {
        let database = try XCTUnwrap(database)
        let existing = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.alice)
        try importVector()

        XCTAssertEqual(
            try count("SELECT count(*) FROM conversations WHERE kind = 'direct' AND recipient_aci = ?", [Self.alice]), 1
        )
        XCTAssertEqual(try rows("conversations", "id = 'conv-alice'"), 0, "merged onto \(existing)")
        XCTAssertEqual(try rows("conversations", "id = ? AND pinned = 1 AND title = 'Alice Liddell'", [existing]), 1)
    }

    func testAPlaceholderGroupIsUpgradedInPlace() throws {
        let database = try XCTUnwrap(database)
        let placeholder = GroupRecord(
            id: Self.groupId, key: Data(repeating: 0x01, count: 32), revision: 0, name: nil, serverConfirmed: false
        )
        let conversationID = try GroupStore(database: database).save(placeholder)
        try importVector()

        XCTAssertEqual(try count("SELECT count(*) FROM groups"), 1)
        XCTAssertEqual(try rows("groups", "conversation_id = ? AND server_confirmed = 1", [conversationID]), 1)
        XCTAssertEqual(try count("SELECT count(*) FROM conversations WHERE kind = 'group'"), 1)
        XCTAssertEqual(
            try count("SELECT count(*) FROM conversations WHERE id = ? AND title = 'Book club'", [conversationID]), 1
        )
    }

    func testAnAbsentTitleStaysAbsentAndNeverReplacesAKnownOne() throws {
        let database = try XCTUnwrap(database)
        let existing = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.cara)
        try database.queue.write { db in
            try db.execute(sql: "UPDATE conversations SET title = 'Kept' WHERE id = ?", arguments: [existing])
        }
        let vector = Self.vectorData()
        // No contact (so no username-derived title): the snapshot's conversation has no title either.
        try LinkedStateImportStore(database: database).importInitialState(
            LinkedStateImportData(
                contacts: [], groups: vector.groups, conversations: vector.conversations, settings: vector.settings
            ),
            snapshotId: "snap", timestamp: 1
        )
        XCTAssertEqual(try count("SELECT count(*) FROM conversations WHERE id = ? AND title = 'Kept'", [existing]), 1)
    }

    // MARK: - One transaction

    func testAFailureMidImportRollsBackEverythingIncludingTheCompletionMarker() throws {
        let database = try XCTUnwrap(database)
        var data = Self.vectorData()
        let broken = LinkedStateImportData.Contact(
            aci: Self.bob, numberHashes: ["x"], profileKey: Data(count: 31), username: nil
        )
        data = LinkedStateImportData(
            contacts: data.contacts + [broken], groups: data.groups, conversations: data.conversations,
            settings: data.settings
        )
        let store = LinkedStateImportStore(database: database)

        XCTAssertThrowsError(try store.importInitialState(data, snapshotId: "snap", timestamp: 1))

        XCTAssertFalse(try store.isInitialSyncComplete(), "no marker without the whole import")
        XCTAssertEqual(try count("SELECT count(*) FROM discovered_contacts"), 0, "an earlier contact was left behind")
        XCTAssertEqual(try count("SELECT count(*) FROM conversations"), 0)
        XCTAssertEqual(try count("SELECT count(*) FROM groups"), 0)
    }

    // MARK: - Settings: no echo, no PUT, per-device columns untouched

    func testTheImportNeverQueuesAPrivacyEchoNorADiscoverabilityPut() throws {
        let database = try XCTUnwrap(database)
        try importVector()

        let publications = try AccountStateStore(database: database).pendingPublications(now: 1_900_000_000_000)
        let privacy = publications.filter {
            if case .privacy = $0 {
                true
            } else {
                false
            }
        }
        XCTAssertTrue(privacy.isEmpty, "the imported privacy toggles were echoed back to the account")
        XCTAssertNil(try PreferencesStore(database: database).pendingDiscoverability(), "a discoverability PUT is owed")
        XCTAssertEqual(
            try count("SELECT timestamp FROM account_state_versions WHERE key = 'privacy'"), 1_800_000_900_000,
            "the privacy version is stamped with the snapshot's timestamp"
        )
    }

    func testANewerAccountStateChangeSurvivesAnOlderSnapshot() throws {
        let database = try XCTUnwrap(database)
        let newer = SyncedPrivacy(
            readReceipts: true, typingIndicators: true, linkPreviews: true, defaultTimerSeconds: 0
        )
        try database.queue.write { db in
            XCTAssertTrue(try MessageStore.applyPrivacy(newer, timestamp: 2_000_000_000_000, db: db))
        }
        try importVector(timestamp: 1_800_000_900_000)

        let preferences = try PreferencesStore(database: database).read()
        XCTAssertTrue(preferences.readReceipts, "an older snapshot overwrote a newer synced change")
        XCTAssertEqual(preferences.defaultTimerSeconds, 0)
    }

    func testPerDeviceSettingsAreNeverTouched() throws {
        let database = try XCTUnwrap(database)
        let store = PreferencesStore(database: database)
        var local = try store.read()
        local.blockScreenshots = false
        local.alwaysRelayCalls = true
        try store.write(local)
        try store.writeMessagePreviews(false)
        try store.writeInAppSounds(false)

        try importVector()

        let after = try store.read()
        XCTAssertFalse(after.blockScreenshots)
        XCTAssertTrue(after.alwaysRelayCalls)
        XCTAssertFalse(try store.readMessagePreviews())
        XCTAssertFalse(try store.readInAppSounds())
    }
}
