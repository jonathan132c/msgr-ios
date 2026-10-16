import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-2.9-IOS: peer profiles and the one title rule. Every surface (chat row, header, initials, notification title)
/// reads `conversations.title`, so these tests pin that title through the production readers: `ChatListSnapshot`,
/// `ConversationSnapshot` and `MessageStore.notificationTitle`.
final class PeerProfileStoreTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let key = Data(repeating: 0x11, count: 32)
    private static let otherKey = Data(repeating: 0x22, count: 32)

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

    /// The three stores over the test database.
    private struct Stores {
        let peers: PeerProfileStore
        let conversations: ConversationStore
        let messages: MessageStore
    }

    private func stores() throws -> Stores {
        let database = try XCTUnwrap(database)
        return Stores(
            peers: PeerProfileStore(database: database),
            conversations: ConversationStore(database: database),
            messages: MessageStore(database: database)
        )
    }

    private func title(_ conversationID: String) throws -> String? {
        try XCTUnwrap(database).queue.read { db in
            try String.fetchOne(db, sql: "SELECT title FROM conversations WHERE id = ?", arguments: [conversationID])
        }
    }

    private func applyText(_ messages: MessageStore, key: Data?, guid: String = UUID().uuidString) throws -> String? {
        let outcome = try messages.apply(
            .text(timestamp: 10, body: "hi", quote: nil, profileKey: key),
            guid: guid,
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1000
        )
        guard case let .storedText(messageID, _) = outcome else { return nil }
        return messageID
    }

    func testAMessageCarryingAKeyLearnsItInItsOwnTransactionAndOwesAFetch() throws {
        let all = try stores()
        let peers = all.peers
        let messages = all.messages
        let guid = UUID().uuidString
        _ = try applyText(messages, key: Self.key, guid: guid)

        let profile = try XCTUnwrap(try peers.profile(aci: Self.peer.uppercased()))
        XCTAssertEqual(profile.profileKey, Self.key)
        XCTAssertTrue(profile.needsFetch)
        XCTAssertEqual(try peers.pendingFetches(now: 0), [PeerProfileFetch(aci: Self.peer, profileKey: Self.key)])

        // A replayed envelope is a duplicate: nothing (key included) is applied twice.
        XCTAssertEqual(
            try messages.apply(
                .text(timestamp: 10, body: "hi", quote: nil, profileKey: Self.otherKey),
                guid: guid,
                sourceAci: Self.peer,
                sourceDeviceId: 1,
                receivedAt: 1000
            ),
            .duplicate
        )
        XCTAssertEqual(try peers.profile(aci: Self.peer)?.profileKey, Self.key)
    }

    func testTheSameKeyAgainOwesNoNewFetchButAChangedKeyDoes() throws {
        let all = try stores()
        let peers = all.peers
        XCTAssertTrue(try peers.learnProfileKey(aci: Self.peer, key: Self.key))
        XCTAssertTrue(try peers.recordFetch(
            aci: Self.peer,
            key: Self.key,
            profile: FetchedProfile(name: ProfileName("Mara"), about: nil, avatar: nil),
            now: 5
        ))
        XCTAssertFalse(try peers.learnProfileKey(aci: Self.peer, key: Self.key))
        XCTAssertEqual(try peers.pendingFetches(now: 10), [])
        XCTAssertTrue(try peers.learnProfileKey(aci: Self.peer, key: Self.otherKey))
        XCTAssertEqual(try peers.pendingFetches(now: 10).map(\.profileKey), [Self.otherKey])
        XCTAssertThrowsError(try peers.learnProfileKey(aci: Self.peer, key: Data(count: 31)))
        XCTAssertThrowsError(try peers.learnProfileKey(aci: "not-an-aci", key: Self.key))
    }

    func testAPeerWithoutAKeyIsNeverListedForAFetch() throws {
        let all = try stores()
        let peers = all.peers
        let conversations = all.conversations
        try conversations.openOrCreateDirectConversation(aci: Self.peer, knownUsername: Username("mara.42"))
        XCTAssertEqual(try peers.pendingFetches(now: .max), [])
        XCTAssertEqual(try peers.staleProfiles(olderThan: .max, now: .max), [])
    }

    func testTheUsernameTitlesTheConversationUntilADecryptedNameReplacesIt() throws {
        let all = try stores()
        let peers = all.peers
        let conversations = all.conversations
        let messages = all.messages
        let id = try conversations.openOrCreateDirectConversation(aci: Self.peer, knownUsername: Username("Mara.42"))
        XCTAssertEqual(try title(id), "mara.42")

        let messageID = try XCTUnwrap(try applyText(messages, key: Self.key))
        XCTAssertEqual(try messages.notificationTitle(messageID: messageID), "mara.42")
        XCTAssertTrue(try peers.recordFetch(
            aci: Self.peer,
            key: Self.key,
            profile: FetchedProfile(name: ProfileName(" Mara L "), about: ProfileAbout("hi"), avatar: Data([1, 2])),
            now: 20
        ))

        XCTAssertEqual(try title(id), "Mara L")
        XCTAssertEqual(try messages.notificationTitle(messageID: messageID), "Mara L")
        XCTAssertEqual(try messages.snapshot(conversationID: id).title, "Mara L")
        XCTAssertEqual(try conversations.snapshot(ChatListQuery()).entries.first { $0.id == id }?.title, "Mara L")
        XCTAssertEqual(try AvatarMonogram.initials(for: XCTUnwrap(title(id))), "ML")
        let directs = try Fixture.count(
            XCTUnwrap(database),
            "SELECT count(*) FROM conversations WHERE kind = 'direct'",
            []
        )
        XCTAssertEqual(directs, 1, "a duplicate conversation appeared")
    }

    func testABlankNameFallsBackToTheUsernameAndNothingKnownLeavesTheTitleAlone() throws {
        let all = try stores()
        let peers = all.peers
        let conversations = all.conversations
        let messages = all.messages
        _ = try applyText(messages, key: Self.key)
        let id = try conversations.openOrCreateDirectConversation(aci: Self.peer)
        XCTAssertEqual(try peers.peerAci(conversationID: id), Self.peer)
        XCTAssertNil(try title(id), "no name is invented")

        XCTAssertTrue(try peers.recordFetch(
            aci: Self.peer,
            key: Self.key,
            profile: FetchedProfile(name: nil, about: nil, avatar: nil),
            now: 1
        ))
        XCTAssertNil(try title(id), "a nameless profile with no username still invents nothing")

        try peers.rememberUsername(aci: Self.peer, username: XCTUnwrap(Username("mara.42")))
        XCTAssertEqual(try title(id), "mara.42")
    }

    func testAFetchForAKeyThatChangedMeanwhileIsNotRecorded() throws {
        let all = try stores()
        let peers = all.peers
        try peers.learnProfileKey(aci: Self.peer, key: Self.key)
        try peers.learnProfileKey(aci: Self.peer, key: Self.otherKey)
        XCTAssertFalse(try peers.recordFetch(
            aci: Self.peer,
            key: Self.key,
            profile: FetchedProfile(name: ProfileName("Old"), about: nil, avatar: nil),
            now: 1
        ))
        XCTAssertNil(try peers.profile(aci: Self.peer)?.name)
        XCTAssertTrue(try XCTUnwrap(try peers.profile(aci: Self.peer)).needsFetch)
    }

    func testAFailureBacksOffKeepsTheFetchOwedAndKeepsWhatWasKnown() throws {
        let all = try stores()
        let peers = all.peers
        let conversations = all.conversations
        let id = try conversations.openOrCreateDirectConversation(aci: Self.peer)
        try peers.learnProfileKey(aci: Self.peer, key: Self.key)
        XCTAssertTrue(try peers.recordFetch(
            aci: Self.peer,
            key: Self.key,
            profile: FetchedProfile(name: ProfileName("Mara"), about: nil, avatar: nil),
            now: 1
        ))
        try peers.learnProfileKey(aci: Self.peer, key: Self.otherKey)

        XCTAssertEqual(try peers.recordFetchFailure(aci: Self.peer, retryAt: 100), 1)
        XCTAssertEqual(try peers.recordFetchFailure(aci: Self.peer, retryAt: 200), 2)
        XCTAssertEqual(try peers.pendingFetches(now: 199), [], "still backing off")
        XCTAssertEqual(try peers.pendingFetches(now: 200).count, 1)
        XCTAssertEqual(try title(id), "Mara", "a failure never clears the known name")

        XCTAssertTrue(try peers.recordFetchWithoutProfile(aci: Self.peer, key: Self.otherKey, now: 300))
        XCTAssertEqual(try peers.pendingFetches(now: 1000), [])
        XCTAssertEqual(try title(id), "Mara")
        let profile = try XCTUnwrap(try peers.profile(aci: Self.peer))
        XCTAssertEqual(profile.fetchAttempts, 0)
        XCTAssertEqual(profile.fetchedAt, 300)
    }

    func testStaleProfilesAreThoseFetchedBeforeTheCutoff() throws {
        let all = try stores()
        let peers = all.peers
        try peers.learnProfileKey(aci: Self.peer, key: Self.key)
        try peers.recordFetch(
            aci: Self.peer,
            key: Self.key,
            profile: FetchedProfile(name: ProfileName("Mara"), about: nil, avatar: nil),
            now: 50
        )
        XCTAssertEqual(try peers.staleProfiles(olderThan: 50, now: 60), [])
        XCTAssertEqual(try peers.staleProfiles(olderThan: 51, now: 60).map(\.aci), [Self.peer])
    }

    func testANewConversationWithAKnownPeerIsTitledAtOnce() throws {
        let all = try stores()
        let peers = all.peers
        let conversations = all.conversations
        try peers.learnProfileKey(aci: Self.peer, key: Self.key)
        try peers.recordFetch(
            aci: Self.peer,
            key: Self.key,
            profile: FetchedProfile(name: ProfileName("Mara"), about: nil, avatar: nil),
            now: 1
        )
        let id = try conversations.openOrCreateDirectConversation(aci: Self.peer)
        XCTAssertEqual(try title(id), "Mara")
    }

    func testTheLiveChatListObservationEmitsTheResolvedTitle() async throws {
        let all = try stores()
        let peers = all.peers
        let conversations = all.conversations
        let id = try conversations.openOrCreateDirectConversation(aci: Self.peer)
        try peers.learnProfileKey(aci: Self.peer, key: Self.key)
        let initial = expectation(description: "the untitled row")
        let resolved = expectation(description: "the resolved title")
        let stream = conversations.chatList(ChatListQuery())
        let consumer = Task {
            var sawInitial = false
            for try await snapshot in stream {
                let entry = snapshot.entries.first { $0.id == id }
                if !sawInitial, entry?.title == nil {
                    sawInitial = true
                    initial.fulfill()
                } else if entry?.title == "Mara" {
                    resolved.fulfill()
                    return
                }
            }
        }
        await fulfillment(of: [initial], timeout: 5)
        try peers.recordFetch(
            aci: Self.peer,
            key: Self.key,
            profile: FetchedProfile(name: ProfileName("Mara"), about: nil, avatar: nil),
            now: 1
        )
        await fulfillment(of: [resolved], timeout: 5)
        consumer.cancel()
    }
}
