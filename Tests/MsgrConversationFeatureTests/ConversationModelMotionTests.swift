import Foundation
@testable import MsgrConversationFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-21.2-IOS at the model layer, over the seeded Conversation artboard in a real encrypted temp database: the
/// entrance each arriving row runs is published with the row (send() clears the draft in that same update, before
/// asynchronous storage), only for a row new at the newest message, never on opening; a receive fades the typing
/// row first; and once an entrance ended it is dropped, so the row has no `TimelineView`. Every wait is on the model's
/// own observed change, bounded. The typing-fade and settling cases live in `ConversationModelMotionTests+Settling`.
@MainActor
final class ConversationModelMotionTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var directory: URL?
    private(set) var messages: MessageStore?
    private var conversations: ConversationStore?
    private var model: ConversationModel?
    private var messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let sendGate = ManualSleeper()
    let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar).addingTimeInterval(3600))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationModelMotionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        let conversations = ConversationStore(database: database)
        try ConversationFixture.seed(conversations: conversations, messages: messages, calendar: Self.calendar)
        self.messages = messages
        self.conversations = conversations
        let clock = clock
        let sendGate = sendGate
        messaging = RecordingMessaging { conversationID, body, messageID in
            // This is a manually released storage gate, not elapsed time or an animation sleep.
            try await sendGate.sleeper(.zero)
            let id = try messages.insertOutgoingText(
                conversationID: conversationID,
                body: body,
                quote: nil,
                timestamp: Int64((clock.now.timeIntervalSince1970 * 1000).rounded()),
                messageID: messageID
            ).id
            try messages.markSent(messageID: id)
        }
        let model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: messaging,
            now: { clock.now },
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB"),
            sleep: sleeper.sleeper
        )
        model.motion.now = { clock.now }
        self.model = model
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        sleeper.cancelAll()
        sendGate.cancelAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    var nowMilliseconds: Int64 {
        Int64((clock.now.timeIntervalSince1970 * 1000).rounded())
    }

    func started() async throws -> ConversationModel {
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the conversation loads") { model.phase == .ready && !model.rows.isEmpty }
        return model
    }

    func receive(_ id: String) throws {
        try XCTUnwrap(conversations).insertMessage(NewMessage(
            id: id, conversationID: ConversationFixture.conversationID,
            timestamp: nowMilliseconds, body: "Arrived \(id)", direction: .incoming
        ))
    }

    // MARK: Gating

    func testOpeningTheConversationRunsNoEntrance() async throws {
        let model = try await started()
        XCTAssertEqual(model.rowEntrances, [:], "opening animated the history")
        XCTAssertNil(model.typingFade)
    }

    func testAMessageReceivedAtTheBottomRisesInFromItsArrival() async throws {
        let model = try await started()
        try receive("motion-in")
        await waitUntil("the received row arrives") { model.rows.last?.id == "motion-in" }
        XCTAssertEqual(model.rowEntrances, ["motion-in": MessageEntrance(kind: .receive, start: clock.now)])
        clock.advance(seconds: 0.5)
        model.settleMotion()
        XCTAssertTrue(model.rowEntrances.isEmpty, "a receive was still running after 500 ms of motion time")
    }

    func testSendPublishesTheRowAndEntranceWithDraftClearingBeforeStorage() async throws {
        try await assertQuotedSend(body: "Lifted at the bottom", enlargedEmojiCount: nil)
    }

    func testEmojiSendPublishesTheRowAndEntranceWithDraftClearingBeforeStorage() async throws {
        try await assertQuotedSend(body: "😶\u{200D}🌫 👍🏽", enlargedEmojiCount: 2)
    }

    private func assertQuotedSend(body: String, enlargedEmojiCount: Int?) async throws {
        let model = try await started()
        let before = model.rows.count
        model.quote(messageID: ConversationFixture.questionID)
        let quoted = try XCTUnwrap(model.quote)
        model.draft = body
        model.send()
        // These are send()'s synchronous effects: no await or messaging completion may precede the assertions.
        XCTAssertEqual(model.draft, "")
        XCTAssertNil(model.quote)
        XCTAssertEqual(model.rows.count, before + 1, "clearing the draft must publish its bubble in the same update")
        let id = try XCTUnwrap(model.rows.last?.id)
        XCTAssertEqual(model.rows.last?.text, body)
        XCTAssertEqual(model.rows.last?.enlargedEmojiCount, enlargedEmojiCount)
        XCTAssertEqual(model.rows.last?.quoteAuthor, quoted.author)
        XCTAssertEqual(model.rows.last?.quoteText, quoted.text)
        XCTAssertEqual(model.rowEntrances[id], MessageEntrance(kind: .send, start: clock.now))
        XCTAssertEqual(model.motion.pendingSends, 0)

        let parked = expectation(description: "send is held before storing its outgoing row")
        sendGate.fulfill(parked, whenParked: .zero)
        await fulfillment(of: [parked], timeout: 5)
        let stored = try XCTUnwrap(messages).snapshot(conversationID: model.conversationID)
        XCTAssertFalse(stored.messages.contains { $0.id == id })
        XCTAssertEqual(model.rows.last?.id, id, "a delayed messaging operation removed the pending bubble")
        clock.advance(seconds: 0.5)
        model.settleMotion()
        XCTAssertTrue(model.rowEntrances.isEmpty, "the send exceeded 500 ms of motion time")

        model.draft = "The next draft"
        sendGate.release(.zero)
        await waitUntil("the stored send replaces the pending row by the same ID", timeout: 5) {
            model.rows.last?.id == id && model.rows.last?.caption.contains("Sent") == true
        }
        XCTAssertEqual(model.rows.last?.enlargedEmojiCount, enlargedEmojiCount)
        XCTAssertEqual(model.rows.count, before + 1, "storage duplicated the pending row")
        XCTAssertEqual(model.draft, "The next draft", "storage cleared a newer draft")
        XCTAssertTrue(model.rowEntrances.isEmpty, "storage restarted an entrance that already settled")
    }

    func testUnrelatedSnapshotsKeepThePendingSendUntilItsExactIDIsStored() async throws {
        let model = try await started()
        let previous = model.rows
        let before = model.rows.count
        model.draft = "Still being stored"
        model.send()
        let id = try XCTUnwrap(model.rows.last?.id)
        let entrance = try XCTUnwrap(model.rowEntrances[id])
        let parked = expectation(description: "the pending send is held before an unrelated receive")
        sendGate.fulfill(parked, whenParked: .zero)
        await fulfillment(of: [parked], timeout: 5)

        clock.advance(seconds: 0.1)
        try receive("while-send-is-pending")
        await waitUntil("an incoming snapshot arrives while the send is still held", timeout: 5) {
            model.rows.contains { $0.id == "while-send-is-pending" }
        }
        XCTAssertEqual(model.rows.count, before + 2)
        XCTAssertEqual(Array(model.rows.prefix(before)), previous, "the pending merge reordered existing system rows")
        XCTAssertEqual(model.rows.filter { $0.id == id }.count, 1)
        XCTAssertEqual(model.rowEntrances[id], entrance, "an unrelated snapshot restarted the send")
        XCTAssertNotNil(model.rowEntrances["while-send-is-pending"], "the pending row masked the receive arrival")

        sendGate.release(.zero)
        await waitUntil("the pending send receives its stored status", timeout: 5) {
            model.rows.contains { $0.id == id && $0.caption.contains("Sent") }
        }
        XCTAssertEqual(model.rows.count, before + 2)
        XCTAssertEqual(model.rowEntrances[id], entrance, "the stored row restarted the send")
    }

    func testConcurrentIdenticalSendsKeepDistinctRowsThroughStorage() async throws {
        let model = try await started()
        let before = model.rows.count
        for _ in 0 ..< 2 {
            model.draft = "Same text"
            model.send()
        }
        let ids = Set(model.rows.suffix(2).map(\.id))
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(model.rows.count, before + 2)
        let parked = expectation(description: "both identical sends are held before storage")
        sendGate.fulfill(parked, whenParked: .zero, count: 2)
        await fulfillment(of: [parked], timeout: 5)
        sendGate.release(.zero)
        await waitUntil("both identical sends have stored rows", timeout: 5) {
            model.rows.filter { ids.contains($0.id) && $0.caption.contains("Sent") }.count == 2
        }
        XCTAssertEqual(model.rows.count, before + 2)
        XCTAssertEqual(Set(model.rows.filter { $0.text == "Same text" }.map(\.id)), ids)
    }

    func testAMessageReceivedWhileReadingHistoryHasNoEntrance() async throws {
        let model = try await started()
        model.observeListPosition { false }
        try receive("motion-history")
        await waitUntil("the received row arrives") { model.rows.last?.id == "motion-history" }
        XCTAssertEqual(model.rowEntrances, [:], "the new-messages pill case animated")
    }

    func testTheComposersSendFromHistoryIsAddedWithoutAnEntrance() async throws {
        // AC3: a row arriving while isAtBottom was false gets no entrance (so no TimelineView), the composer's own
        // send included; MSGR-4.11-IOS's follow still scrolls the list to it.
        let model = try await started()
        model.observeListPosition { false }
        model.draft = "Lifted"
        model.send()
        XCTAssertEqual(model.draft, "", "the composer is not empty at once")
        XCTAssertEqual(model.rows.last?.text, "Lifted", "a history send did not publish its bubble synchronously")
        XCTAssertEqual(model.rowEntrances, [:], "a send from history animated")
        let id = try XCTUnwrap(model.rows.last?.id)
        let parked = expectation(description: "the history send is held before storage")
        sendGate.fulfill(parked, whenParked: .zero)
        await fulfillment(of: [parked], timeout: 5)
        sendGate.release(.zero)
        await waitUntil("the send from history reaches its stored snapshot", timeout: 5) {
            model.rows.last?.id == id && model.rows.last?.caption.contains("Sent") == true
        }
        XCTAssertEqual(model.rowEntrances, [:], "a send from history animated")
        XCTAssertEqual(model.motion.pendingSends, 0, "the send was not taken by its row")
    }

    func testAFailedSendLeavesNoPendingEntranceForALaterRow() async throws {
        let model = try await started()
        let before = model.rows
        messaging.failNextSendText()
        model.draft = "Failed send"
        model.send()
        await waitUntil("the send failure reaches the model", timeout: 5) { model.sendFailed }
        XCTAssertEqual(model.rows, before)
        XCTAssertEqual(model.motion.pendingSends, 0)
        XCTAssertTrue(model.rowEntrances.isEmpty)
    }
}
