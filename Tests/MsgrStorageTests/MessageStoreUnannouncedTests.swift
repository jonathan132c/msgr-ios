import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-4.27-IOS: `newestUnannouncedIncomingMessageID(processedSince:)` — the message an alert push's extension
/// announces when the app's wake stored it first — over `v18_extension_notified`, now "this message already had its one
/// notification". Red before MSGR-4.27-IOS: the API did not exist.
final class MessageStoreUnannouncedTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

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

    private func store() throws -> MessageStore {
        try MessageStore(database: XCTUnwrap(database))
    }

    /// Stores an incoming text processed at `processedAt` and returns its id.
    private func text(_ body: String, processedAt: Int64, timestamp: Int64? = nil) throws -> String {
        let outcome = try store().apply(
            .text(timestamp: timestamp ?? processedAt, body: body, quote: nil),
            guid: UUID().uuidString, sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: processedAt
        )
        guard case let .storedText(id, _) = outcome else {
            XCTFail("not stored")
            return ""
        }
        return id
    }

    func testTheNewestUnannouncedIncomingMessageIsNamedAndAMarkedOneNeverIs() throws {
        let messages = try store()
        let older = try text("Older", processedAt: 2000)
        let newest = try text("Newest", processedAt: 3000)

        XCTAssertEqual(try messages.newestUnannouncedIncomingMessageID(processedSince: 1000), newest)

        try messages.markExtensionNotified(messageIDs: [newest])
        XCTAssertEqual(
            try messages.newestUnannouncedIncomingMessageID(processedSince: 1000), older,
            "an announced message is never named again"
        )

        try messages.markExtensionNotified(messageIDs: [older.uppercased()])
        XCTAssertNil(try messages.newestUnannouncedIncomingMessageID(processedSince: 1000))
    }

    func testAMessageProcessedBeforeTheBoundIsNeverNamed() throws {
        let messages = try store()
        _ = try text("Stored long ago", processedAt: 500)

        XCTAssertNil(
            try messages.newestUnannouncedIncomingMessageID(processedSince: 1000),
            "an old, never-marked row must not be resurrected by a later push"
        )
    }

    /// Failure before GET returns must discover a message that the app stored, bannered and marked meanwhile.
    /// The checkpoint also excludes an unrelated banner that existed before the extension started.
    func testTheDrainCheckpointFindsNewArrivalsIncludingAnnouncedAndReadMessages() throws {
        let messages = try store()
        let empty = try messages.notificationProcessingCheckpoint()
        XCTAssertEqual(empty, 0)
        let older = try text("Existing banner A", processedAt: 2000)
        try messages.markExtensionNotified(messageIDs: [older])
        let checkpoint = try messages.notificationProcessingCheckpoint()

        XCTAssertNil(try messages.newestAnnounceableIncomingMessageID(processedAfter: checkpoint))

        // Use the SAME processing timestamp: a time bound cannot distinguish A from B.
        let newest = try text("Bannered during the drain B", processedAt: 2000)
        try messages.markExtensionNotified(messageIDs: [newest])
        let conversation = try XCTUnwrap(messages.notificationConversation(messageID: newest))
        try messages.markRead(conversationID: conversation, messageIDs: [newest])

        XCTAssertEqual(try messages.newestAnnounceableIncomingMessageID(processedAfter: checkpoint), newest)
        XCTAssertNil(try messages.newestUnannouncedIncomingMessageID(processedSince: 0))
        let afterBanner = try messages.notificationProcessingCheckpoint()
        XCTAssertNil(try messages.newestAnnounceableIncomingMessageID(processedAfter: afterBanner))
        // Envelope insertion order, not a wall clock that can move backward, determines arrivals after the boundary.
        let later = try text("Clock moved back", processedAt: 1000)
        XCTAssertEqual(try messages.newestAnnounceableIncomingMessageID(processedAfter: checkpoint), later)
    }

    func testTheDrainCheckpointIgnoresReceiptsOutgoingMessagesAndNonAnnounceableSystemRows() throws {
        let messages = try store()
        let checkpoint = try messages.notificationProcessingCheckpoint()
        _ = try messages.markProcessed(guid: "receipt-after-checkpoint", receivedAt: 2000)
        _ = try messages.apply(
            .sentText(
                destinationAci: Self.peer, timestamp: 2000, body: "Own-device sync", quote: nil,
                expireTimerSeconds: nil
            ),
            guid: "sync-after-checkpoint", sourceAci: UUID().uuidString, sourceDeviceId: 2, receivedAt: 2000
        )
        _ = try messages.apply(
            .timerUpdate(timestamp: 2000, expireTimerSeconds: 30),
            guid: "timer-after-checkpoint", sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 2000
        )
        XCTAssertNil(try messages.newestAnnounceableIncomingMessageID(processedAfter: checkpoint))

        let outcome = try messages.apply(
            .undecryptable(timestamp: 2000),
            guid: "undecryptable-after-checkpoint", sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 2000
        )
        guard case let .storedUndecryptable(id) = outcome else { return XCTFail("not stored") }
        try messages.markExtensionNotified(messageIDs: [id])
        XCTAssertEqual(try messages.newestAnnounceableIncomingMessageID(processedAfter: checkpoint), id)
    }

    /// A message queued while the phone was offline is still new on this device: the bound uses its local processing
    /// time, not the sender's timestamp. Equal processing times use insertion order so every selection is stable.
    func testDelayedMessagesAndTiedProcessingTimesUseLocalArrivalOrder() throws {
        let messages = try store()
        let first = try text("Recent sender timestamp", processedAt: 1000, timestamp: 9000)
        let second = try text("Queued while offline", processedAt: 2000, timestamp: 10)
        let third = try text("Same processing instant", processedAt: 2000, timestamp: 5)

        XCTAssertEqual(try messages.newestUnannouncedIncomingMessageID(processedSince: 1000), third)
        try messages.markExtensionNotified(messageIDs: [third])
        XCTAssertEqual(try messages.newestUnannouncedIncomingMessageID(processedSince: 1000), second)
        try messages.markExtensionNotified(messageIDs: [second])
        XCTAssertEqual(
            try messages.newestUnannouncedIncomingMessageID(processedSince: 1000), first,
            "the lower bound is inclusive"
        )
    }

    /// An own-device sent sync and a timer system row both have processed envelopes, but neither is an incoming
    /// message notification. A later empty alert must not invent a banner for them.
    func testOutgoingAndTimerRowsAreNeverAnnouncedByAnEmptyDrain() throws {
        let messages = try store()
        let outgoing = try messages.apply(
            .sentText(
                destinationAci: Self.peer, timestamp: 2000, body: "From my laptop", quote: nil, expireTimerSeconds: nil
            ),
            guid: "own-device-sync", sourceAci: UUID().uuidString, sourceDeviceId: 2, receivedAt: 2000
        )
        guard case let .storedSentSync(outgoingID, _) = outgoing else { return XCTFail("not stored") }
        let timer = try messages.apply(
            .timerUpdate(timestamp: 3000, expireTimerSeconds: 30),
            guid: "timer-update", sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 3000
        )
        guard case let .timerApplied(timerID, _) = timer else { return XCTFail("not stored") }

        XCTAssertNil(try messages.newestUnannouncedIncomingMessageID(processedSince: 1000))
        XCTAssertFalse(try messages.isRecentAnnounceableIncomingMessage(messageID: outgoingID, processedSince: 1000))
        XCTAssertFalse(try messages.isRecentAnnounceableIncomingMessage(messageID: timerID, processedSince: 1000))
    }

    func testAReadMessageIsNeverNamed() throws {
        let messages = try store()
        let id = try text("Already read", processedAt: 2000)
        let conversation = try XCTUnwrap(messages.notificationConversation(messageID: id))

        try messages.markRead(conversationID: conversation, messageIDs: [id])

        XCTAssertNil(try messages.newestUnannouncedIncomingMessageID(processedSince: 1000))
    }

    /// The extension's check before it replaces an app banner: a recent incoming message — announced or read or not —
    /// in any case of its id; never an old or unknown one. Read state alone does not dismiss a delivered banner.
    func testARecentIncomingMessageIsReplaceableWhetherOrNotAnnouncedOrRead() throws {
        let messages = try store()
        let id = try text("Bannered", processedAt: 2000)
        try messages.markExtensionNotified(messageIDs: [id])

        XCTAssertTrue(try messages.isRecentAnnounceableIncomingMessage(messageID: id, processedSince: 1000))
        XCTAssertTrue(
            try messages.isRecentAnnounceableIncomingMessage(messageID: id.uppercased(), processedSince: 1000)
        )
        XCTAssertFalse(try messages.isRecentAnnounceableIncomingMessage(messageID: id, processedSince: 3000), "too old")
        XCTAssertFalse(try messages.isRecentAnnounceableIncomingMessage(messageID: "unknown", processedSince: 1000))

        let conversation = try XCTUnwrap(messages.notificationConversation(messageID: id))
        try messages.markRead(conversationID: conversation, messageIDs: [id])
        XCTAssertTrue(
            try messages.isRecentAnnounceableIncomingMessage(messageID: id, processedSince: 1000),
            "a read message's banner still needs replacement if it remains on screen"
        )
        XCTAssertNil(
            try messages.newestUnannouncedIncomingMessageID(processedSince: 1000),
            "read messages are only replaced when the notification center actually reports their app banner"
        )
    }

    func testAnUndecryptableRowIsAnnounceableButAReceiptOnlyEnvelopeNamesNothing() throws {
        let messages = try store()
        _ = try messages.markProcessed(guid: "receipt-only", receivedAt: 2000)
        XCTAssertNil(try messages.newestUnannouncedIncomingMessageID(processedSince: 1000))

        let outcome = try messages.apply(
            .undecryptable(timestamp: 3000),
            guid: "g-undecryptable", sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: 3000
        )
        guard case let .storedUndecryptable(id) = outcome else { return XCTFail("not stored") }

        XCTAssertEqual(try messages.newestUnannouncedIncomingMessageID(processedSince: 1000), id)
    }
}
