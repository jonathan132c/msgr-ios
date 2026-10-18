import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-11.32-IOS: the MSGR-5.7-IOS review follow-ups on the conversation model, over the same real encrypted temp
/// database (the pinned Conversation artboard) and recording messaging fake as `ConversationModelInteractionTests`:
/// an edit sets the unsent draft and quote aside and gives them back, and the pinned banner never asks the list to
/// scroll to a message outside the loaded window. Every wait is on the fake's recorded call, bounded at 1 s.
@MainActor
final class ConversationModelEditPinTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var directory: URL?
    private var messages: MessageStore?
    private var conversations: ConversationStore?
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar))
    private var models: [ConversationModel] = []

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationModelEditPinTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        let conversations = ConversationStore(database: database)
        try ConversationFixture.seedPinned(conversations: conversations, messages: messages, calendar: Self.calendar)
        self.messages = messages
        self.conversations = conversations
    }

    override func tearDown() async throws {
        models.forEach { $0.stop() }
        models = []
        sleeper.cancelAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func started() async throws -> ConversationModel {
        let messages = try XCTUnwrap(messages)
        let clock = clock
        let model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: messaging,
            now: { clock.now },
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB"),
            sleep: sleeper.sleeper
        )
        models.append(model)
        model.start()
        await waitUntil("the conversation loads") { model.phase == .ready }
        return model
    }

    private func waitForCalls(_ description: String, _ condition: @escaping ([RecordingMessaging.Call]) -> Bool) async {
        let expectation = expectation(description: description)
        messaging.fulfill(expectation, when: condition)
        await fulfillment(of: [expectation], timeout: 1)
    }

    private var nowMilliseconds: Int64 {
        Int64((clock.now.timeIntervalSince1970 * 1000).rounded())
    }

    // MARK: - Edit keeps the draft and quote

    func testCancelEditRestoresTheDraftAndQuoteFromBeforeTheEdit() async throws {
        let model = try await started()
        model.draft = "half a thought"
        model.quote(messageID: ConversationFixture.callMeID)

        model.beginEdit(messageID: ConversationFixture.replyID)
        XCTAssertEqual(model.draft, ConversationFixture.editedReplyText)
        XCTAssertNil(model.quote, "the edit hides the quote")
        model.cancelEdit()

        XCTAssertNil(model.editingMessageID)
        XCTAssertEqual(model.draft, "half a thought")
        XCTAssertEqual(model.quote?.messageID, ConversationFixture.callMeID)
    }

    /// Starting an edit while one is open keeps what was set aside first, never the open edit's text.
    func testBeginningAnEditWhileEditingKeepsTheFirstDraft() async throws {
        let model = try await started()
        model.draft = "half a thought"

        model.beginEdit(messageID: ConversationFixture.replyID)
        model.draft = "changed my mind"
        model.beginEdit(messageID: ConversationFixture.replyID)
        model.cancelEdit()

        XCTAssertEqual(model.draft, "half a thought")
        XCTAssertNil(model.quote)
    }

    /// Sending the edit replaces the body and then gives the composer back its draft and quote, unsent.
    func testSendingAnEditRestoresTheDraftAndQuoteAndSendsNoText() async throws {
        let model = try await started()
        model.draft = "half a thought"
        model.quote(messageID: ConversationFixture.callMeID)

        model.beginEdit(messageID: ConversationFixture.replyID)
        model.draft = "Notes at 10."
        model.send()

        await waitForCalls("the edit") {
            $0.contains(.edit(messageID: ConversationFixture.replyID, body: "Notes at 10."))
        }
        XCTAssertNil(model.editingMessageID)
        XCTAssertEqual(model.draft, "half a thought")
        XCTAssertEqual(model.quote?.messageID, ConversationFixture.callMeID)
        XCTAssertFalse(messaging.calls.contains {
            if case .text = $0 {
                true
            } else {
                false
            }
        }, "the restored draft is not sent")
    }

    // MARK: - Pinned banner outside the loaded window

    /// A full window of newer messages, so every pinned message falls outside the loaded snapshot.
    private func pushThePinsOutOfTheLoadedWindow() throws {
        let conversations = try XCTUnwrap(conversations)
        let start = nowMilliseconds
        for index in 1 ... MessageStore.conversationWindow {
            try conversations.insertMessage(NewMessage(
                id: "filler-\(index)",
                conversationID: ConversationFixture.conversationID,
                timestamp: start + Int64(index),
                body: "filler \(index)"
            ))
        }
    }

    /// The "Pinned message" fallback has no row to scroll to, so a tap never names a dead scroll target; it still
    /// advances to the next pin.
    func testTappingAPinOutsideTheLoadedWindowScrollsNowhereAndAdvances() async throws {
        try pushThePinsOutOfTheLoadedWindow()
        let model = try await started()
        let banner = try XCTUnwrap(model.pinnedBanner)
        XCTAssertEqual(banner.text, "Pinned message")
        XCTAssertFalse(model.rows.contains { $0.id == banner.messageID })
        XCTAssertTrue(model.canTapPinnedBanner, "another pin to advance to")

        XCTAssertNil(model.tapPinnedBanner(), "no scroll to a message that is not loaded")
        XCTAssertEqual(model.pinnedBanner?.counter, "2 of 3")
    }

    /// A lone pin outside the loaded window: a tap could do nothing at all, so the banner is not tappable.
    func testALonePinOutsideTheLoadedWindowIsNotTappable() async throws {
        let messages = try XCTUnwrap(messages)
        for id in [ConversationFixture.replyID, ConversationFixture.callMeID] {
            try messages.recordOwnPin(messageID: id, unpin: true, at: nowMilliseconds + 10)
        }
        try pushThePinsOutOfTheLoadedWindow()
        let model = try await started()
        XCTAssertEqual(model.pinnedBanner?.counter, "1 of 1")
        XCTAssertEqual(model.pinnedBanner?.messageID, ConversationFixture.laterID)

        XCTAssertFalse(model.canTapPinnedBanner)
        XCTAssertNil(model.tapPinnedBanner())
    }
}
