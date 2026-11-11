import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-4.26-IOS: the composer's unsent text survives the screen going away and a NEW `ConversationModel` (the one
/// the chat list pushes on reopen) for the same conversation, keyed to that conversation only, over a real encrypted
/// temp database seeded with the Conversation artboard. Draft reads and writes run off the main actor, so every wait is
/// on the model's own observed change (`isDraftLoaded`, `storedDraft`, pending writes) or the fake's recorded call,
/// bounded, never a sleep.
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
        let drained = expectation(description: "all draft jobs finish before removing the database")
        DraftStoreQueue.run {} completion: { _ in drained.fulfill() }
        await fulfillment(of: [drained], timeout: 5)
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

    /// Opens a conversation and waits until its snapshot is on screen and its stored draft was read.
    private func opened(_ id: String = ConversationFixture.conversationID) async throws -> ConversationModel {
        let model = try makeModel(id)
        model.start()
        model.isVisible = true
        await waitUntil("\(id) loads with its draft read") { model.phase == .ready && model.isDraftLoaded }
        return model
    }

    /// Backs out of `model`'s screen and waits until the store answered the draft write it queued.
    private func backOut(_ model: ConversationModel, expecting draft: String?) async {
        model.screenDisappeared()
        await waitUntil("the draft write lands") {
            model.draftState.pendingWrites == 0 && model.storedDraft == draft
        }
    }

    private func stored(_ conversationID: String = ConversationFixture.conversationID) throws -> String? {
        try XCTUnwrap(messages).draft(conversationID: conversationID)
    }

    // MARK: - AC1: back out, reopen

    func testATypedDraftSurvivesBackingOutAndReopeningTheSameConversation() async throws {
        let first = try await opened()
        first.draft = Self.typed

        await backOut(first, expecting: Self.typed)
        XCTAssertEqual(try stored(), Self.typed, "backing out did not keep the unsent text")

        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, Self.typed, "the reopened composer lost the unsent text")
        XCTAssertTrue(reopened.canSend)
    }

    func testTheAppLockStopKeepsTheDraftToo() async throws {
        let first = try await opened()
        first.draft = "locked mid-sentence"
        first.stop()
        await waitUntil("the app lock's draft write lands") { first.storedDraft == "locked mid-sentence" }

        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, "locked mid-sentence")
    }

    /// Reopening queues the read immediately, without waiting for the old screen's asynchronous save to finish.
    func testReopeningBeforeThePreviousSaveFinishesRestoresTheDraft() async throws {
        let first = try await opened()
        first.draft = Self.typed
        first.screenDisappeared()

        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, Self.typed)
        XCTAssertEqual(first.storedDraft, Self.typed)
    }

    func testARestoreNeverOverwritesTextAlreadyInTheComposer() async throws {
        try XCTUnwrap(messages).setDraft("old draft", conversationID: ConversationFixture.conversationID)
        let model = try makeModel()
        model.draft = "typed first"
        model.start()
        await waitUntil("the conversation loads") { model.phase == .ready && model.isDraftLoaded }
        XCTAssertEqual(model.storedDraft, "old draft")
        XCTAssertEqual(model.draft, "typed first")
    }

    /// The store is read off the main actor, so the user can type and send before the read lands: the late read must
    /// neither put the old draft back into the emptied composer nor leave it stored.
    func testASendBeforeTheRestoreLandsNeitherRestoresNorKeepsTheOldDraft() async throws {
        try XCTUnwrap(messages).setDraft("old draft", conversationID: ConversationFixture.conversationID)
        let model = try makeModel()
        model.start()
        XCTAssertFalse(model.isDraftLoaded, "the draft read ran on the main actor inside start()")
        model.draft = "quick reply"
        model.send()

        await waitUntil("the read and the clearing write land") {
            model.isDraftLoaded && model.draftState.pendingWrites == 0 && model.storedDraft == nil
        }
        XCTAssertEqual(model.draft, "", "the late read put the old draft back after a send")
        XCTAssertNil(try stored(), "the old draft outlived the send")
    }

    func testClearingTheComposerBeforeBackingOutClearsTheStoredDraft() async throws {
        try XCTUnwrap(messages).setDraft("stale", conversationID: ConversationFixture.conversationID)
        let model = try await opened()
        XCTAssertEqual(model.draft, "stale")
        model.draft = ""
        await backOut(model, expecting: nil)

        XCTAssertNil(try stored())
        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, "")
    }

    /// The committed value is still nil when the second stop runs. It must clear the queued save anyway.
    func testClearingTheComposerWhileASaveIsQueuedClearsTheDraft() async throws {
        let model = try await opened()
        model.draft = Self.typed
        model.stop()
        model.draft = ""
        await backOut(model, expecting: nil)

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
        await backOut(first, expecting: Self.typed)

        let other = try await opened(Self.otherID)
        XCTAssertEqual(other.draft, "", "another conversation's composer shows the first one's draft")
        XCTAssertNil(try stored(Self.otherID))
    }

    func testEachConversationGetsBackOnlyItsOwnDraft() async throws {
        let mara = try await opened()
        mara.draft = "for Mara"
        await backOut(mara, expecting: "for Mara")
        let jonas = try await opened(Self.otherID)
        jonas.draft = "for Jonas"
        await backOut(jonas, expecting: "for Jonas")

        let maraAgain = try await opened()
        XCTAssertEqual(maraAgain.draft, "for Mara")
        await backOut(maraAgain, expecting: "for Mara")
        let jonasAgain = try await opened(Self.otherID)
        XCTAssertEqual(jonasAgain.draft, "for Jonas")
    }

    // MARK: - Send

    func testSendingClearsTheStoredDraft() async throws {
        try XCTUnwrap(messages).setDraft("about to send", conversationID: ConversationFixture.conversationID)
        let model = try await opened()
        XCTAssertEqual(model.storedDraft, "about to send")
        model.send()
        await waitUntil("the clearing write lands") { model.storedDraft == nil }
        XCTAssertNil(try stored(), "a sent message stayed behind as a draft")

        await backOut(model, expecting: nil)
        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, "", "the reopened composer brought the sent text back")
    }

    /// Send runs in the same main-actor turn as stop, while the stored value still says there is no draft to clear.
    func testSendingWhileASaveIsQueuedClearsTheDraft() async throws {
        let model = try await opened()
        model.draft = Self.typed
        model.stop()
        model.send()
        await waitUntil("the queued save and send's clearing write finish") { model.draftState.pendingWrites == 0 }

        XCTAssertNil(try stored(), "the queued save brought back text already sent")
        XCTAssertNil(model.storedDraft)
        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, "")
    }

    /// A new draft matching the old committed text must still be saved after Send's pending clear.
    func testStoppingWhileASendClearIsQueuedKeepsTheNewDraft() async throws {
        try XCTUnwrap(messages).setDraft(Self.typed, conversationID: ConversationFixture.conversationID)
        let model = try await opened()
        model.send()
        model.draft = Self.typed
        await backOut(model, expecting: Self.typed)

        XCTAssertEqual(try stored(), Self.typed)
        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, Self.typed)
    }

    func testAFailedSaveDoesNotMarkTheDraftAsStored() async throws {
        let model = try makeModel("missing-conversation")
        model.start()
        await waitUntil("the missing conversation's draft read finishes") { model.isDraftLoaded }
        model.draft = Self.typed
        model.stop()
        await waitUntil("the failed draft write finishes") { model.draftState.pendingWrites == 0 }

        XCTAssertNil(model.storedDraft, "a failed save was reported as persisted")
    }

    /// While an own message is being edited, backing out keeps the draft that was set aside, never the edit buffer.
    func testBackingOutMidEditKeepsTheSetAsideDraft() async throws {
        let model = try await opened()
        await waitUntil("the artboard's rows load") { model.rows.count == 4 }
        model.draft = "half a thought"
        model.beginEdit(messageID: ConversationFixture.replyID)
        XCTAssertEqual(model.editingMessageID, ConversationFixture.replyID)
        XCTAssertNotEqual(model.draft, "half a thought", "the composer did not switch to the edit buffer")

        await backOut(model, expecting: "half a thought")
        XCTAssertEqual(try stored(), "half a thought")
        let reopened = try await opened()
        XCTAssertEqual(reopened.draft, "half a thought")
        XCTAssertNil(reopened.editingMessageID)
    }
}
