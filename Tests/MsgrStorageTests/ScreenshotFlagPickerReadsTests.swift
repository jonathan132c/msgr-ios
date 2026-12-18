import Foundation
import GRDB
import MsgrCore
@testable import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: the remaining person-avatar surfaces read the peer's stored "allows screenshots" flag — the New
/// message contacts, Add members' batched lookup, the Calls tab (live) and the Stories tab (live, never a group row).
final class ScreenshotFlagPickerReadsTests: XCTestCase {
    private static let peer = "00000000-0000-4000-8000-000000000011"
    private static let other = "00000000-0000-4000-8000-000000000012"
    private static let now: Int64 = 1_767_312_000_000

    private var directory: URL?
    private var database: MsgrDatabase?
    private var conversationID = ""

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: directory), keychain: Fixture.registeredKeychain()
        )
        self.database = database
        conversationID = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.peer)
        _ = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.other)
        try database.queue.write { db in
            try db.execute(
                sql: "INSERT INTO peer_profiles (aci, screenshots_allowed) VALUES (?, 0), (?, 0)",
                arguments: [Self.peer, Self.other]
            )
        }
    }

    override func tearDownWithError() throws {
        try? database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func setFlag(_ allowed: Bool, aci: String = peer) throws {
        try XCTUnwrap(database).queue.write { db in
            try db.execute(
                sql: "UPDATE peer_profiles SET screenshots_allowed = ? WHERE aci = ?",
                arguments: [allowed ? 1 : 0, aci]
            )
        }
    }

    func testNewMessageContactsCarryTheStoredFlag() throws {
        let store = try ConversationStore(database: XCTUnwrap(database))
        XCTAssertEqual(try store.newMessageContacts().filter(\.screenshotsAllowed).count, 0)
        try setFlag(true)
        let flagged = try store.newMessageContacts().filter(\.screenshotsAllowed).map(\.id)
        XCTAssertEqual(flagged, [conversationID])
    }

    func testTheBatchedLookupAnswersOnlyFlaggedAcis() throws {
        let peers = try PeerProfileStore(database: XCTUnwrap(database))
        XCTAssertEqual(try peers.screenshotsAllowedAcis([]), [])
        XCTAssertEqual(try peers.screenshotsAllowedAcis([Self.peer, Self.other]), [])
        try setFlag(true)
        XCTAssertEqual(try peers.screenshotsAllowedAcis([Self.peer.uppercased(), Self.other]), [Self.peer])
    }

    func testTheCallsTabRowFollowsTheFlagLive() async throws {
        let messages = try MessageStore(database: XCTUnwrap(database))
        try messages.recordCall(CallHistoryRecord(
            callId: "call-1", peerAci: Self.peer, direction: .incoming, video: false, startedAt: Self.now,
            outcome: .missed
        ))
        XCTAssertEqual(try messages.callHistory().map(\.peerScreenshotsAllowed), [false])
        let initial = expectation(description: "the row without the flag")
        let flagged = expectation(description: "the flagged row")
        let stream = messages.callHistoryUpdates()
        let consumer = Task {
            var sawInitial = false
            for try await entries in stream {
                guard let allowed = entries.first?.peerScreenshotsAllowed else { continue }
                if !sawInitial, !allowed {
                    sawInitial = true
                    initial.fulfill()
                } else if sawInitial, allowed {
                    flagged.fulfill()
                    return
                }
            }
        }
        await fulfillment(of: [initial], timeout: 5)
        try setFlag(true)
        await fulfillment(of: [flagged], timeout: 5)
        consumer.cancel()
    }

    /// Add members and Find contacts observe the batched lookup: a stored change reaches the open screen.
    func testTheBatchedLookupFollowsTheFlagLive() async throws {
        let peers = try PeerProfileStore(database: XCTUnwrap(database))
        let stream = try peers.screenshotsAllowedAcisUpdates([Self.peer.uppercased(), Self.other])
        let (consumer, steps) = follow(stream, through: [[], [Self.peer], []])
        await fulfillment(of: [steps[0]], timeout: 5)
        try setFlag(true)
        await fulfillment(of: [steps[1]], timeout: 5)
        try setFlag(false)
        await fulfillment(of: [steps[2]], timeout: 5)
        consumer.cancel()
        XCTAssertThrowsError(try peers.screenshotsAllowedAcisUpdates(["not-an-aci"]))
    }

    /// A linked device's own avatar observes its own aci's stored flag.
    func testOneAcisFlagFollowsLive() async throws {
        let peers = try PeerProfileStore(database: XCTUnwrap(database))
        let (consumer, steps) = try follow(peers.screenshotsAllowedUpdates(aci: Self.peer), through: [false, true])
        await fulfillment(of: [steps[0]], timeout: 5)
        try setFlag(true)
        await fulfillment(of: [steps[1]], timeout: 5)
        consumer.cancel()
    }

    /// The primary's own avatar observes its Block screenshots setting: allowed = the setting is off.
    func testThePrimarysOwnFlagFollowsBlockScreenshotsLive() async throws {
        let database = try XCTUnwrap(database)
        try setBlockScreenshots(true)
        let stream = PreferencesStore(database: database).screenshotsAllowedUpdates()
        let (consumer, steps) = follow(stream, through: [false, true, false])
        await fulfillment(of: [steps[0]], timeout: 5)
        try setBlockScreenshots(false)
        await fulfillment(of: [steps[1]], timeout: 5)
        try setBlockScreenshots(true)
        await fulfillment(of: [steps[2]], timeout: 5)
        consumer.cancel()
    }

    private func setBlockScreenshots(_ on: Bool) throws {
        try XCTUnwrap(database).queue.write { db in
            try db.execute(sql: "UPDATE preferences SET block_screenshots = ?", arguments: [on ? 1 : 0])
        }
    }

    /// Consumes `stream`, fulfilling the n-th expectation when it publishes `expected[n]`, in order.
    private func follow<T: Equatable & Sendable>(
        _ stream: AsyncThrowingStream<T, any Error>,
        through expected: [T]
    ) -> (Task<Void, any Error>, [XCTestExpectation]) {
        let steps = expected.map { expectation(description: "the stream publishes \($0)") }
        let consumer = Task {
            var index = 0
            for try await value in stream where index < expected.count && value == expected[index] {
                steps[index].fulfill()
                index += 1
            }
        }
        return (consumer, steps)
    }

    func testADirectStoryRowCarriesTheAuthorsFlag() throws {
        let database = try XCTUnwrap(database)
        let store = StoryStore(database: database, now: { Self.now })
        let story = NewStory(timestamp: Self.now - 1000, body: "hello", background: "#3E6B14", font: "body")
        XCTAssertNil(try store.receive(story, authorAci: Self.peer, guid: "a", receivedAt: Self.now))
        XCTAssertEqual(try store.snapshot().map(\.peerScreenshotsAllowed), [false])
        try setFlag(true)
        let row = try XCTUnwrap(store.snapshot().first)
        XCTAssertFalse(row.isGroup)
        XCTAssertTrue(row.peerScreenshotsAllowed)
    }
}
