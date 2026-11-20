import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-22.4-IOS task 2: the conversation screen's typing row reads the process's ONE typing state (the map the Chats
/// tab reads) through `ConversationTypingObserving`, never a second stored copy. Over the seeded artboard (whose store
/// still holds Mara's `conversation_typing` row) and a scripted seam; every wait is on the model's observed change.
@MainActor
final class ConversationSharedTypingTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// A typing seam the test drives: every `yield` is one update of the shared state for the open conversation.
    private struct ScriptedTyping: ConversationTypingObserving {
        let stream: AsyncStream<ConversationTyping?>
        let continuation: AsyncStream<ConversationTyping?>.Continuation

        init() {
            (stream, continuation) = AsyncStream<ConversationTyping?>.makeStream()
        }

        func typingUpdates(conversationID _: String) -> AsyncStream<ConversationTyping?> {
            stream
        }
    }

    private var directory: URL?
    private var messages: MessageStore?
    private var conversations: ConversationStore?
    private var model: ConversationModel?
    private let typing = ScriptedTyping()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationSharedTypingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        let conversations = ConversationStore(database: database)
        try ConversationFixture.seed(
            conversations: conversations,
            messages: messages,
            calendar: Self.calendar
        )
        self.messages = messages
        self.conversations = conversations
        let clock = clock
        model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: RecordingMessaging(),
            now: { clock.now },
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB"),
            typing: typing
        )
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        typing.continuation.finish()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func started() async throws -> ConversationModel {
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the seeded conversation loads") { model.phase == .ready && model.rows.count == 4 }
        return model
    }

    private func mara(startedAt offset: TimeInterval = 0) -> ConversationTyping {
        ConversationTyping(firstNames: ["Mara"], lastStartedAt: clock.now.addingTimeInterval(offset))
    }

    /// The seeded store holds Mara's typing row; with the shared state installed (and holding no typer) the row stays
    /// hidden — the snapshot that loaded the rows applied the typing decision synchronously.
    func testTheStoredTypingRowIsNeverReadWhileTheSharedStateIsInstalled() async throws {
        let model = try await started()

        XCTAssertNil(model.typingText, "the screen read the stored conversation_typing row, a second typing state")
    }

    func testTheRowShowsAndClearsWithTheSharedState() async throws {
        let model = try await started()
        typing.continuation.yield(mara())
        await waitUntil("the shared state's typer shows") { model.typingText == "Mara is typing" }

        typing.continuation.yield(nil)
        await waitUntil("the shared state's clear (stopped / 15 s) hides the row") { model.typingText == nil }
    }

    func testAMessageFromThePeerClearsTheRowInItsOwnSnapshotAndAStaleValueStaysHidden() async throws {
        let model = try await started()
        let messages = try XCTUnwrap(messages)
        typing.continuation.yield(mara())
        await waitUntil("Mara types") { model.typingText == "Mara is typing" }

        try await Task.detached {
            _ = try messages.apply(
                .text(timestamp: 1, body: "here", quote: nil),
                guid: "landed",
                sourceAci: ConversationFixture.peerAci,
                sourceDeviceId: 1,
                receivedAt: 2
            )
        }.value
        await waitUntil("the landed message clears the row with the bubble") {
            model.rows.count == 5 && model.typingText == nil
        }

        // The state's value from before the message (same start) arrives late; the stream then ends, so awaiting the
        // reader's task means every value was handled.
        typing.continuation.yield(mara())
        typing.continuation.finish()
        await model.sharedTypingObservation?.value
        XCTAssertNil(model.typingText, "a typing value from before the landed message showed again")
    }

    func testAFreshStartAfterTheLandedMessageShows() async throws {
        let model = try await started()
        let messages = try XCTUnwrap(messages)
        typing.continuation.yield(mara())
        await waitUntil("Mara types") { model.typingText == "Mara is typing" }
        try await Task.detached {
            _ = try messages.apply(
                .text(timestamp: 1, body: "here", quote: nil),
                guid: "landed",
                sourceAci: ConversationFixture.peerAci,
                sourceDeviceId: 1,
                receivedAt: 2
            )
        }.value
        await waitUntil("cleared with the bubble") { model.rows.count == 5 && model.typingText == nil }

        typing.continuation.yield(mara(startedAt: 1))

        await waitUntil("a start after the message shows") { model.typingText == "Mara is typing" }
    }

    /// Report blocks the chat and wipes it but leaves the in-memory typing entry until its 15 s expiry; the row reads
    /// the snapshot's block flag (like `reportViewedIfNeeded`), so it hides in the snapshot that carries the block.
    func testReportHidesTheSharedTypingRowInTheBlockingSnapshot() async throws {
        let model = try await started()
        let conversations = try XCTUnwrap(conversations)
        typing.continuation.yield(mara())
        await waitUntil("Mara types") { model.typingText == "Mara is typing" }

        try await Task.detached {
            try conversations.report(conversationID: ConversationFixture.conversationID, reportedAt: 3)
        }.value
        // `rows` is observed; the snapshot that empties them is the one carrying the block flag.
        await waitUntil("the Report snapshot arrives") { model.rows.isEmpty && model.snapshot?.isBlocked == true }

        XCTAssertNil(model.typingText, "a reported (blocked) chat kept showing the peer's typing")
    }

    func testTheGroupCopyFollowsTheChatRowsRule() {
        XCTAssertNil(ConversationPresenter.groupTypingText(firstNames: []))
        XCTAssertEqual(ConversationPresenter.groupTypingText(firstNames: ["Ines"]), "Ines is typing")
        XCTAssertEqual(
            ConversationPresenter.groupTypingText(firstNames: ["Ines", "Jonas"]),
            "Ines and Jonas are typing"
        )
        XCTAssertEqual(
            ConversationPresenter.groupTypingText(firstNames: ["Ines", "Jonas", "Mara"]),
            "3 people are typing"
        )
    }
}
