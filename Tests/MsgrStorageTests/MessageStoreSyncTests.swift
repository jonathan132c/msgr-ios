import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-7.3-IOS: a text sent from another of the account's devices (`sentSync`) applied over a real encrypted temp
/// database — an OUTGOING, sent row in the conversation with its destination, in the same transaction as its guid.
final class MessageStoreSyncTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: MessageStore?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        store = MessageStore(database: database)
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func sentText(_ destination: String, body: String = "x") -> IncomingContent {
        .sentText(destinationAci: destination, timestamp: 90, body: body, quote: nil, expireTimerSeconds: nil)
    }

    func testASentSyncIsAnOutgoingSentRowInTheDestinationsConversation() throws {
        let store = try XCTUnwrap(store)
        let own = UUID().uuidString.lowercased()
        let outcome = try store.apply(
            sentText(Self.peer.uppercased(), body: "from my laptop"),
            guid: "s",
            sourceAci: own,
            sourceDeviceId: 2,
            receivedAt: 91
        )
        guard case let .storedSentSync(id, conversation) = outcome else { return XCTFail("unexpected \(outcome)") }

        XCTAssertEqual(try store.recipientAci(conversationID: conversation), Self.peer, "created for the destination")
        let message = try XCTUnwrap(store.snapshot(conversationID: conversation).messages.first)
        XCTAssertEqual(message.id, id)
        XCTAssertEqual(message.direction, .outgoing)
        XCTAssertEqual(message.status, .sent)
        XCTAssertEqual(message.body, "from my laptop")
        XCTAssertEqual(message.timestamp, 90)
        XCTAssertTrue(try store.unreadIncoming(conversationID: conversation).isEmpty, "our own message is never unread")
        XCTAssertTrue(try store.isProcessed(guid: "s"))
        XCTAssertEqual(
            try store.apply(sentText(Self.peer), guid: "s", sourceAci: own, sourceDeviceId: 2, receivedAt: 92),
            .duplicate
        )
        // A read receipt from the peer lifts it like any outgoing row.
        XCTAssertEqual(
            try store.apply(
                .receipt(.read, timestamps: [90]),
                guid: "r",
                sourceAci: Self.peer,
                sourceDeviceId: 1,
                receivedAt: 93
            ),
            .receiptApplied(updated: 1)
        )
    }

    func testASentSyncToADestinationThatIsNotAnAciRecordsOnlyTheGuid() throws {
        let store = try XCTUnwrap(store)
        let outcome = try store.apply(
            sentText("not-an-aci"),
            guid: "n",
            sourceAci: UUID().uuidString,
            sourceDeviceId: 2,
            receivedAt: 1
        )
        XCTAssertEqual(outcome, .ignored)
        XCTAssertTrue(try store.isProcessed(guid: "n"))
    }
}
