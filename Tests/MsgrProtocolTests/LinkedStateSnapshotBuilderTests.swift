import Foundation
import GRDB
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-7.4-IOS AC3: the producer over a REAL encrypted database written through the production stores builds exactly
/// the closed inventory — contacts / discovery matches, authorized groups, conversation metadata, account-synced
/// settings — and nothing else: no history, recovery / backup state, own profile key, per-device setting, local-only
/// name, placeholder or left group.
final class LinkedStateSnapshotBuilderTests: XCTestCase {
    private var directory: URL?
    private let ownAci = "0a0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a"

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func seededDatabase() throws -> MsgrDatabase {
        let party = try ProtocolFixture.party(name: "phone", in: XCTUnwrap(directory))
        try LinkedStateFixture.seed(party.database, ownAci: ownAci)
        return party.database
    }

    func testTheSnapshotOfTheSeededStoresIsExactlyTheNamedState() throws {
        let database = try seededDatabase()

        let snapshot = try LinkedStateSnapshot(LinkedStateInventoryStore(database: database).read())

        XCTAssertEqual(snapshot, LinkedStateFixture.expected(ownAci: ownAci))
        XCTAssertEqual(try LinkedStateSnapshot.decode(snapshot.encoded()), snapshot, "round trip")
    }

    func testExcludedStateIsAbsentFromTheEncodedBytes() throws {
        let database = try seededDatabase()
        let bytes = try LinkedStateSnapshot(LinkedStateInventoryStore(database: database).read()).encoded()
        let text = try XCTUnwrap(String(bytes: bytes, encoding: .utf8))

        let excludedValues = [
            LinkedStateFixture.historyBody, LinkedStateFixture.localOnlyMemberName, "Floor 3 rep",
            LinkedStateFixture.placeholderName, LinkedStateFixture.leftGroupName, "an unsent draft",
            LinkedStateFixture.placeholderGroupID, LinkedStateFixture.leftGroupID,
            LinkedStateFixture.ownProfileKey.base64EncodedString(),
            LinkedStateFixture.placeholderKey.base64EncodedString(),
        ]
        for value in excludedValues {
            XCTAssertFalse(text.contains(value), "an excluded value leaked into the snapshot: \(value.prefix(16))")
        }
        XCTAssertNil(bytes.range(of: LinkedStateFixture.ownProfileKey))
        let excludedKeys = [
            "appLock", "blockScreenshots", "alwaysRelayCalls", "registrationLock", "messagePreviews", "backup",
            "recovery", "identityKey", "unreadCount", "draft", "folder", "messages", "body", "avatar", "displayName",
            "label", "about", "appearance", "theme", "number\"",
        ]
        for key in excludedKeys {
            XCTAssertFalse(text.contains("\"\(key)"), "an excluded field is in the document: \(key)")
        }
    }

    /// The schema is closed by construction: these are ALL the stored properties each type has.
    func testTheSchemaIsClosed() throws {
        func labels(_ value: Any) -> [String] {
            Mirror(reflecting: value).children.compactMap(\.label).sorted()
        }
        let snapshot = LinkedStateFixture.expected(ownAci: ownAci)
        XCTAssertEqual(labels(snapshot), ["contacts", "conversations", "groups", "settings", "v"])
        XCTAssertEqual(
            try labels(XCTUnwrap(snapshot.contacts.first)),
            ["aci", "numberHashes", "profileKey", "username"]
        )
        XCTAssertEqual(
            try labels(XCTUnwrap(snapshot.groups.first)),
            [
                "description",
                "groupId",
                "inviteLinkApproval",
                "inviteLinkId",
                "key",
                "members",
                "name",
                "permissions",
                "revision",
                "timerSeconds",
            ]
        )
        XCTAssertEqual(
            try labels(XCTUnwrap(snapshot.conversations.first)),
            ["blocked", "groupId", "id", "kind", "pinned", "recipientAci", "requestState", "timerSeconds", "title"]
        )
        XCTAssertEqual(
            labels(snapshot.settings),
            [
                "defaultTimerSeconds",
                "findByNumber",
                "linkPreviews",
                "numberVisibility",
                "readReceipts",
                "typingIndicators",
                "username",
            ]
        )
    }

    /// MSGR-2.12-IOS: a direct conversation titled only by the address-book name of the contact the user picked is
    /// exported WITHOUT a title — that name never leaves the phone — while a title from a learned username is kept.
    func testAContactNameOnlyTitleIsNeverExported() throws {
        let database = try seededDatabase()
        let dana = "77777777-7777-4777-8777-777777777777"
        let contactName = "Dana from my address book"
        try ConversationStore(database: database).insertConversation(NewConversation(
            id: "conv-dana", kind: .direct, title: nil, recipientAci: dana
        ))
        let peers = PeerProfileStore(database: database)
        try peers.rememberContactName(aci: dana, name: contactName)
        let localTitle = try database.queue.read { db in
            try String.fetchOne(db, sql: "SELECT title FROM conversations WHERE id = 'conv-dana'")
        }
        XCTAssertEqual(localTitle, contactName, "the local fallback title is kept on this device")

        let inventory = try LinkedStateInventoryStore(database: database).read()
        let row = try XCTUnwrap(inventory.conversations.first { $0.id == "conv-dana" })
        XCTAssertNil(row.title, "a contact-name-only title is exported as absent")
        let bytes = LinkedStateSnapshot(inventory).encoded()
        let text = try XCTUnwrap(String(bytes: bytes, encoding: .utf8))
        XCTAssertFalse(text.contains(contactName), "the address-book name leaked into the snapshot")

        try peers.rememberUsername(aci: dana, username: XCTUnwrap(Username("dana.42")))
        let learned = try LinkedStateInventoryStore(database: database).read()
        XCTAssertEqual(learned.conversations.first { $0.id == "conv-dana" }?.title, "dana.42")
    }

    func testAMissingPreferencesRowIsCorruptNeverGuessed() throws {
        let database = try seededDatabase()
        try database.queue.write { db in try db.execute(sql: "DELETE FROM preferences") }

        XCTAssertThrowsError(try LinkedStateInventoryStore(database: database).read()) { error in
            XCTAssertEqual(error as? MsgrStorageError, .corruptRecord)
        }
    }

    func testDecodingRefusesAnotherVersionAndDuplicateMergeKeys() throws {
        let snapshot = LinkedStateFixture.expected(ownAci: ownAci)
        let text = try XCTUnwrap(String(bytes: snapshot.encoded(), encoding: .utf8))
        let wrongVersion = text.replacingOccurrences(of: #""v":1"#, with: #""v":2"#)
        XCTAssertThrowsError(try LinkedStateSnapshot.decode(Data(wrongVersion.utf8)))
        let twice = LinkedStateSnapshot(
            contacts: snapshot.contacts + snapshot.contacts.prefix(1),
            groups: snapshot.groups,
            conversations: snapshot.conversations,
            settings: snapshot.settings
        )
        XCTAssertThrowsError(try LinkedStateSnapshot.decode(twice.encoded())) { error in
            XCTAssertEqual(error as? LinkedStateSnapshot.Failure, .malformed)
        }
    }
}
