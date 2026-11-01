import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-2.12-IOS: the chosen contact's address-book name is the THIRD title fallback — profile name, then username,
/// then contact name — written in the conversation-open transaction, never clobbering a better name and never cleared
/// by a nameless fetch. Assertions read the stored `conversations.title` (what every surface renders) and the readers
/// the surfaces use: `ChatListSnapshot`, `ConversationSnapshot` and `MessageStore.notificationTitle`.
final class PeerProfileContactNameTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let key = Data(repeating: 0x11, count: 32)

    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func title(_ conversationID: String) throws -> String? {
        try XCTUnwrap(database).queue.read { db in
            try String.fetchOne(db, sql: "SELECT title FROM conversations WHERE id = ?", arguments: [conversationID])
        }
    }

    private func peers() throws -> PeerProfileStore {
        try PeerProfileStore(database: XCTUnwrap(database))
    }

    private func conversations() throws -> ConversationStore {
        try ConversationStore(database: XCTUnwrap(database))
    }

    private func fetch(_ name: String?) throws {
        let store = try peers()
        try store.learnProfileKey(aci: Self.peer, key: Self.key)
        XCTAssertTrue(try store.recordFetch(
            aci: Self.peer,
            key: Self.key,
            profile: FetchedProfile(name: name.flatMap(ProfileName.init), about: nil, avatar: nil),
            now: 1
        ))
    }

    func testOpeningWithAContactNameTitlesEverySurfaceWithIt() throws {
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer, knownContactName: " Mara Boone ")

        XCTAssertEqual(try title(id), "Mara Boone")
        XCTAssertEqual(try peers().profile(aci: Self.peer)?.contactName, "Mara Boone")
        XCTAssertEqual(try peers().profile(aci: Self.peer)?.displayName, "Mara Boone")
        let messages = try MessageStore(database: XCTUnwrap(database))
        XCTAssertEqual(try messages.snapshot(conversationID: id).title, "Mara Boone")
        XCTAssertEqual(try conversations().snapshot(ChatListQuery()).entries.first { $0.id == id }?.title, "Mara Boone")
        let outcome = try messages.apply(
            .text(timestamp: 10, body: "hi", quote: nil, profileKey: nil),
            guid: UUID().uuidString,
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1000
        )
        guard case let .storedText(messageID, _) = outcome else { return XCTFail("the text was not stored") }
        XCTAssertEqual(try messages.notificationTitle(messageID: messageID), "Mara Boone")
    }

    func testAProfileNameWinsOverTheUsernameAndTheContactName() throws {
        let id = try conversations().openOrCreateDirectConversation(
            aci: Self.peer,
            knownUsername: Username("mara.01"),
            knownContactName: "Mara Contact"
        )
        XCTAssertEqual(try title(id), "mara.01", "the username outranks the contact name")

        try fetch("Mara Real")

        XCTAssertEqual(try title(id), "Mara Real")
    }

    func testTheUsernameWinsOverTheContactNameInEitherOrder() throws {
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer, knownContactName: "Mara Contact")
        XCTAssertEqual(try title(id), "Mara Contact")

        try peers().rememberUsername(aci: Self.peer, username: XCTUnwrap(Username("mara.01")))
        XCTAssertEqual(try title(id), "mara.01", "a later username retitles over the contact name")

        try peers().rememberContactName(aci: Self.peer, name: "Someone Else")
        XCTAssertEqual(try title(id), "mara.01", "a later contact name clobbered the username")
    }

    func testANamelessFetchKeepsTheContactNameAndABlankedProfileNameFallsBackToIt() throws {
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer, knownContactName: "Mara Contact")

        try fetch(nil)
        XCTAssertEqual(try title(id), "Mara Contact", "a nameless fetch cleared the contact name")

        try fetch("Mara Real")
        XCTAssertEqual(try title(id), "Mara Real")
        try peers().learnProfileKey(aci: Self.peer, key: Data(repeating: 0x22, count: 32))
        XCTAssertTrue(try peers().recordFetch(
            aci: Self.peer,
            key: Data(repeating: 0x22, count: 32),
            profile: FetchedProfile(name: nil, about: nil, avatar: nil),
            now: 2
        ))
        XCTAssertEqual(try title(id), "Mara Contact", "a removed profile name did not fall back to the contact")
    }

    func testABlankContactNameStoresNothingAndInventsNoTitle() throws {
        let id = try conversations().openOrCreateDirectConversation(aci: Self.peer, knownContactName: "   ")

        XCTAssertNil(try title(id))
        XCTAssertNil(try peers().profile(aci: Self.peer), "a blank name created a peer row")
        try peers().rememberContactName(aci: Self.peer, name: "")
        XCTAssertNil(try peers().profile(aci: Self.peer))
        XCTAssertThrowsError(try peers().rememberContactName(aci: "+15550101234", name: "Mara"))
    }

    func testReopeningTheSameContactCreatesNoDuplicate() throws {
        let first = try conversations().openOrCreateDirectConversation(aci: Self.peer, knownContactName: "Mara")
        let second = try conversations().openOrCreateDirectConversation(
            aci: Self.peer.uppercased(),
            knownContactName: "Mara B"
        )

        XCTAssertEqual(first, second)
        XCTAssertEqual(try title(first), "Mara B", "the newest contact name is the fallback")
        let directs = try Fixture.count(
            XCTUnwrap(database),
            "SELECT count(*) FROM conversations WHERE kind = 'direct'",
            []
        )
        XCTAssertEqual(directs, 1)
    }
}
