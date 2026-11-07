import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-4.26-IOS: the composer's unsent text survives the screen going away and a NEW `ConversationModel` (the one
/// the chat list pushes on reopen) for the same conversation, keyed to that conversation only, over a real encrypted
/// temp database seeded with the Conversation artboard. Every wait is on the model's own observed change or the fake's
/// recorded call, bounded, never a sleep.
@MainActor
final class ConversationDraftTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let otherID = "draft-other"
    /// Exactly as typed: inner double space, a trailing space and a line break must come back unchanged.
    private static let typed = "See you at 7  — bring the notes \nand the keys "

    private var directory: URL?
    private var messages: MessageStore?
    private var models: [ConversationModel] = []
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationDraftTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        let conversations = ConversationStore(database: database)
        try ConversationFixture.seed(conversations: conversations, messages: messages, calendar: Self.calendar)
        try conversations.insertConversation(
            NewConversation(id: Self.otherID, kind: .direct, title: "Jonas Weber", recipientAci: "jonas-aci")
        )
        self.messages = messages
    }

    override func tearDown() async throws {
        for model in models {
            model.stop()
        }
        models = []
        sleeper.cancelAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A fresh model, as the chat list builds one per push.
    private func makeModel(_ conversationID: String = ConversationFixture.conversationID) throws -> ConversationModel {
        let messages = try XCTUnwrap(messages)
        let clock = clock
        let model = ConversationModel(
            conversationID: conversationID,
            makeStore: { messages },
            messaging: messaging,
            now: { clock.now },
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB"),
            sleep: sleeper.sleeper
        )
        models.append(model)
        return model
    }

    /// Opens a conversation and waits until its snapshot is on screen.
    private func opened(_ id: String = ConversationFixture.conversationID) async throws -> ConversationModel {
        let model = try makeModel(id)
        model.start()
        model.isVisible = true
        await waitUntil("\(id) loads") { model.phase == .ready }
        return model
    }

    private func stored(_ conversationID: String = ConversationFixture.conversationID) throws -> String? {
        try XCTUnwrap(messages).draft(conversationID: conversationID)
    }

    // MARK: - AC1: back out, reopen

    func testATypedDraftSurvivesBackingOutAndReopeningTheSameConversation() async throws {
        let first = try await opened()
        first.draft = Self.typed

        first.screenDisappeared()
        XCTAssertEqual(try stored(), Self.typed, "backing out did not keep the unsent text")

        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, Self.typed, "the reopened composer lost the unsent text")
        XCTAssertTrue(reopened.canSend)
    }

    func testTheAppLockStopKeepsTheDraftToo() async throws {
        let first = try await opened()
        first.draft = "locked mid-sentence"
        first.stop()

        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, "locked mid-sentence")
    }

    func testARestoreNeverOverwritesTextAlreadyInTheComposer() async throws {
        try XCTUnwrap(messages).setDraft("old draft", conversationID: ConversationFixture.conversationID)
        let model = try makeModel()
        model.draft = "typed first"
        model.start()
        await waitUntil("the conversation loads") { model.phase == .ready }
        XCTAssertEqual(model.draft, "typed first")
    }

    func testClearingTheComposerBeforeBackingOutClearsTheStoredDraft() async throws {
        try XCTUnwrap(messages).setDraft("stale", conversationID: ConversationFixture.conversationID)
        let model = try await opened()
        XCTAssertEqual(model.draft, "stale")
        model.draft = ""
        model.screenDisappeared()

        XCTAssertNil(try stored())
        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, "")
    }

    /// Restoring is not typing: no typing indicator reaches the peer, so the only call the send makes is the text.
    func testRestoringADraftSendsNoTypingIndicator() async throws {
        try XCTUnwrap(messages).setDraft("restored", conversationID: ConversationFixture.conversationID)
        let model = try await opened()
        XCTAssertEqual(model.draft, "restored")

        model.send()
        let sent = expectation(description: "the restored text is sent")
        messaging.fulfill(sent) { $0.contains(.text(body: "restored", quoteMessageID: nil)) }
        await fulfillment(of: [sent], timeout: 1)
        XCTAssertEqual(
            messaging.calls,
            [.text(body: "restored", quoteMessageID: nil)],
            "restoring the draft drove the outgoing typing indicator"
        )
    }

    // MARK: - AC2: never across chats

    func testADraftNeverShowsInAnotherConversation() async throws {
        let first = try await opened()
        first.draft = Self.typed
        first.screenDisappeared()

        let other = try await opened(Self.otherID)
        XCTAssertEqual(other.draft, "", "another conversation's composer shows the first one's draft")
        XCTAssertNil(try stored(Self.otherID))
    }

    func testEachConversationGetsBackOnlyItsOwnDraft() async throws {
        let mara = try await opened()
        mara.draft = "for Mara"
        mara.screenDisappeared()
        let jonas = try await opened(Self.otherID)
        jonas.draft = "for Jonas"
        jonas.screenDisappeared()

        let maraAgain = try await opened()
        XCTAssertEqual(maraAgain.draft, "for Mara")
        maraAgain.screenDisappeared()
        let jonasAgain = try await opened(Self.otherID)
        XCTAssertEqual(jonasAgain.draft, "for Jonas")
    }

    // MARK: - Send

    func testSendingClearsTheStoredDraft() async throws {
        try XCTUnwrap(messages).setDraft("about to send", conversationID: ConversationFixture.conversationID)
        let model = try await opened()
        model.send()
        XCTAssertNil(try stored(), "a sent message stayed behind as a draft")

        model.screenDisappeared()
        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, "", "the reopened composer brought the sent text back")
    }

    /// While an own message is being edited, backing out keeps the draft that was set aside, never the edit buffer.
    func testBackingOutMidEditKeepsTheSetAsideDraft() async throws {
        let model = try await opened()
        await waitUntil("the artboard's rows load") { model.rows.count == 4 }
        model.draft = "half a thought"
        model.beginEdit(messageID: ConversationFixture.replyID)
        XCTAssertEqual(model.editingMessageID, ConversationFixture.replyID)
        XCTAssertNotEqual(model.draft, "half a thought", "the composer did not switch to the edit buffer")

        model.screenDisappeared()
        XCTAssertEqual(try stored(), "half a thought")
        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, "half a thought")
        XCTAssertNil(reopened.editingMessageID)
    }
}
