import Foundation
@testable import MsgrConversationFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-32.1-IOS: a size-class flip rebuilds the conversation screen in the other layout without a back-out; the new
/// screen starts from the shell's in-memory mirror of the old one's composer (`restoreSessionDraft`), over a real
/// encrypted temp database seeded with the Conversation artboard. Every wait is on the model's own observed change or
/// the fake's recorded call, bounded, never a sleep.
@MainActor
final class ConversationSessionDraftTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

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
            .appendingPathComponent("ConversationSessionDraftTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database), messages: messages, calendar: Self.calendar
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

    private func makeModel() throws -> ConversationModel {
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
        return model
    }

    private func opened() async throws -> ConversationModel {
        let model = try makeModel()
        model.start()
        model.isVisible = true
        await waitUntil("the conversation loads with its draft read") { model.phase == .ready && model.isDraftLoaded }
        return model
    }

    /// The new screen gets the old one's text at once, even while the old screen's write is still queued behind the
    /// new one's read (the new layout can appear before the old one disappears): the late read of the older stored
    /// draft never replaces it, and the new screen's own teardown persists it.
    func testASessionDraftWinsOverALateStoreReadAndIsPersisted() async throws {
        let messages = try XCTUnwrap(messages)
        try messages.setDraft("older stored draft", conversationID: ConversationFixture.conversationID)
        let model = try makeModel()
        model.start()
        XCTAssertTrue(model.restoreSessionDraft(Self.typed))
        XCTAssertEqual(model.draft, Self.typed)
        await waitUntil("the store's read lands") { model.phase == .ready && model.isDraftLoaded }
        XCTAssertEqual(model.draft, Self.typed, "the late store read replaced the session draft")

        model.screenDisappeared()
        await waitUntil("the draft write lands") {
            model.draftState.pendingWrites == 0 && model.storedDraft == Self.typed
        }
        XCTAssertEqual(try messages.draft(conversationID: ConversationFixture.conversationID), Self.typed)
    }

    /// Restoring the session draft is not typing: the only call a send makes is the text.
    func testRestoringASessionDraftSendsNoTypingIndicator() async throws {
        let model = try await opened()
        XCTAssertTrue(model.restoreSessionDraft("carried over"))

        model.send()
        let sent = expectation(description: "the carried-over text is sent")
        messaging.fulfill(sent) { $0.contains(.text(body: "carried over", quoteMessageID: nil)) }
        await fulfillment(of: [sent], timeout: 1)
        XCTAssertEqual(
            messaging.calls,
            [.text(body: "carried over", quoteMessageID: nil)],
            "restoring the session draft drove the outgoing typing indicator"
        )
    }

    /// Blank text, or a composer that already holds text, is never replaced.
    func testASessionDraftNeverReplacesComposerTextOrRestoresBlankText() async throws {
        let model = try await opened()
        XCTAssertFalse(model.restoreSessionDraft("  \n"))
        XCTAssertEqual(model.draft, "")
        model.draft = "typed here"
        XCTAssertFalse(model.restoreSessionDraft("carried over"))
        XCTAssertEqual(model.draft, "typed here")
        XCTAssertTrue(model.restoreSessionDraft("typed here"), "the composer already shows exactly this text")
    }
}
