import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-5.7-IOS: the conversation model's reactions, edits, pins and message-request / block actions over a real
/// encrypted temp database (the pinned Conversation artboard, `ConversationFixture.seedPinned`) and the recording
/// messaging fake. Every wait is on the model's own observed change or the fake's recorded call, bounded at 1 s.
@MainActor
final class ConversationModelInteractionTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let stranger = "3d2c1b0a-9e8f-4a7b-8c6d-5e4f3a2b1c0d"

    private var directory: URL?
    private var messages: MessageStore?
    private var conversations: ConversationStore?
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar))
    private var models: [ConversationModel] = []

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationModelInteractionTests-\(UUID().uuidString)", isDirectory: true)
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

    private func model(_ conversationID: String = ConversationFixture.conversationID) throws -> ConversationModel {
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

    private func started(_ id: String = ConversationFixture.conversationID) async throws -> ConversationModel {
        let conversationID = id
        let model = try model(conversationID)
        model.start()
        await waitUntil("the conversation loads") { model.phase == .ready }
        return model
    }

    private func waitForCalls(_ description: String, _ condition: @escaping ([RecordingMessaging.Call]) -> Bool) async {
        let expectation = expectation(description: description)
        messaging.fulfill(expectation, when: condition)
        await fulfillment(of: [expectation], timeout: 1)
    }

    private func row(_ model: ConversationModel, _ id: String) throws -> ConversationRow {
        try XCTUnwrap(model.rows.first { $0.id == id })
    }

    // MARK: - Pinned banner (AC3), Edited, reaction pills

    func testThePinnedBannerShowsTheNewestOfThreePinsAndATapAdvancesIt() async throws {
        let model = try await started()

        let banner = try XCTUnwrap(model.pinnedBanner)
        XCTAssertEqual(banner.text, "Pinned: \(ConversationFixture.laterText)")
        XCTAssertEqual(banner.counter, "1 of 3")
        XCTAssertFalse(try row(model, ConversationFixture.questionID).isPinned, "the fourth pin released the oldest")

        XCTAssertEqual(model.tapPinnedBanner(), ConversationFixture.laterID, "a tap scrolls to the pinned message")
        XCTAssertEqual(model.pinnedBanner?.counter, "2 of 3")
        XCTAssertEqual(model.pinnedBanner?.messageID, ConversationFixture.callMeID)
        model.tapPinnedBanner()
        model.tapPinnedBanner()
        XCTAssertEqual(model.pinnedBanner?.counter, "1 of 3", "the counter wraps")
        XCTAssertTrue(model.canTapPinnedBanner, "MSGR-11.32-IOS: a loaded pin is tappable")
    }

    func testAnEditedMessageReadsEditedAndReactionsDrawAsPills() async throws {
        let model = try await started()

        let reply = try row(model, ConversationFixture.replyID)
        XCTAssertEqual(reply.text, ConversationFixture.editedReplyText)
        XCTAssertEqual(reply.caption, "Edited · 14:02 · Read")
        XCTAssertEqual(reply.reactions, [
            ReactionPill(emoji: "❤️", count: 1, isMine: false),
            ReactionPill(emoji: "👍", count: 1, isMine: true),
        ])
    }

    // MARK: - Context menu

    func testReactingSendsAndReactingWithOwnEmojiTakesItBack() async throws {
        let model = try await started()

        model.react(messageID: ConversationFixture.callMeID, emoji: "😂")
        model.react(messageID: ConversationFixture.replyID, emoji: "👍")

        await waitForCalls("both reactions") { $0.count == 2 }
        XCTAssertEqual(Set(messaging.calls), [
            .reaction(messageID: ConversationFixture.callMeID, emoji: "😂", remove: false),
            .reaction(messageID: ConversationFixture.replyID, emoji: "👍", remove: true),
        ])
    }

    func testOnlyOwnRecentMessagesCanBeEditedAndSendReplacesTheBody() async throws {
        let model = try await started()

        XCTAssertTrue(try model.canEdit(row(model, ConversationFixture.replyID)))
        XCTAssertFalse(try model.canEdit(row(model, ConversationFixture.callMeID)), "the peer's message")
        model.beginEdit(messageID: ConversationFixture.callMeID)
        XCTAssertNil(model.editingMessageID)

        model.beginEdit(messageID: ConversationFixture.replyID)
        XCTAssertEqual(model.editingMessageID, ConversationFixture.replyID)
        XCTAssertEqual(model.draft, ConversationFixture.editedReplyText)
        model.draft = "Notes at 10."
        model.send()

        await waitForCalls("the edit") {
            $0.contains(.edit(messageID: ConversationFixture.replyID, body: "Notes at 10."))
        }
        XCTAssertNil(model.editingMessageID)
        XCTAssertFalse(messaging.calls.contains {
            if case .text = $0 {
                true
            } else {
                false
            }
        }, "no new text")
    }

    func testAMessageOlderThan24HoursCannotBeEdited() async throws {
        let model = try await started()
        clock.advance(seconds: 25 * 60 * 60)

        XCTAssertFalse(try model.canEdit(row(model, ConversationFixture.replyID)))
    }

    func testTogglePinUnpinsAPinnedMessageAndPinsAnother() async throws {
        let model = try await started()

        model.togglePin(messageID: ConversationFixture.laterID)
        model.togglePin(messageID: ConversationFixture.questionID)

        await waitForCalls("both pins") { $0.count == 2 }
        XCTAssertEqual(Set(messaging.calls), [
            .pin(messageID: ConversationFixture.laterID, unpin: true),
            .pin(messageID: ConversationFixture.questionID, unpin: false),
        ])
    }

    func testDeleteForMeRemovesTheRowLocallyAndSendsNothing() async throws {
        let model = try await started()

        model.deleteForMe(messageID: ConversationFixture.callMeID)

        await waitUntil("the row is gone") { !model.rows.contains { $0.id == ConversationFixture.callMeID } }
        XCTAssertFalse(model.interactionFailed)
        XCTAssertTrue(messaging.calls.isEmpty)
    }

    /// The app shares one serial database queue; a tap on Delete for me while an envelope apply holds it must not
    /// block the main actor until that write commits.
    func testDeleteForMeDoesNotBlockTheMainActorBehindAnInFlightWrite() async throws {
        let model = try await started()
        let messages = try XCTUnwrap(messages)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let holding = LockedFlag(true)
        DispatchQueue.global().async {
            try? messages.write { _ in
                entered.signal()
                _ = release.wait(timeout: .now() + 5)
                holding.set(false)
            }
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 1), .success, "the competing write holds the queue")

        model.deleteForMe(messageID: ConversationFixture.callMeID)
        let returnedWhileHeld = holding.value
        release.signal()

        XCTAssertTrue(returnedWhileHeld, "Delete for me returned without waiting for the in-flight write")
        await waitUntil("the row is gone") { !model.rows.contains { $0.id == ConversationFixture.callMeID } }
        XCTAssertFalse(model.interactionFailed)
    }

    func testDeleteForMeOfAMissingMessageReportsTheFailure() async throws {
        let model = try await started()

        model.deleteForMe(messageID: "no-such-message")

        await waitUntil("the failure is shown") { model.interactionFailed }
        XCTAssertTrue(messaging.calls.isEmpty)
    }

    // MARK: - Message requests (AC4) and blocks

    /// A stranger's text: a pending request.
    private func strangerRequest() throws -> String {
        let outcome = try XCTUnwrap(messages).apply(
            .text(timestamp: 10, body: "hey", quote: nil),
            guid: "stranger-1",
            sourceAci: Self.stranger,
            sourceDeviceId: 1,
            receivedAt: 11
        )
        guard case let .storedText(_, conversation) = outcome else {
            // Fail loudly: a skip here would let a processing regression pass the gate unseen.
            XCTFail("unexpected \(outcome)")
            throw UnexpectedOutcome(description: "unexpected \(outcome)")
        }
        return conversation
    }

    func testAPendingRequestShowsThePanelAndReportsNothingViewedUntilAccepted() async throws {
        let conversation = try strangerRequest()
        let model = try await started(conversation)
        XCTAssertEqual(model.composerMode, .messageRequest)
        XCTAssertNil(model.pinnedBanner)

        model.isAppActive = true
        model.isVisible = true
        model.draft = "typed anyway"
        model.send()
        model.acceptRequest()
        await waitForCalls("accept") { $0.contains(.accept) }
        XCTAssertEqual(messaging.calls.first, .accept, "nothing was viewed, typed or sent before Accept")
        XCTAssertFalse(messaging.calls.contains {
            if case .text = $0 {
                true
            } else {
                false
            }
        })

        try XCTUnwrap(conversations).acceptRequest(conversationID: conversation)

        await waitUntil("the composer returns") { model.composerMode == .compose }
        await waitForCalls("viewed once accepted") { $0.contains(.viewed) }
    }

    func testBlockUnblockAndReportGoThroughTheSeamAndReportSaysWhereItWent() async throws {
        let conversation = try strangerRequest()
        let model = try await started(conversation)

        model.block()
        model.unblock()
        await waitForCalls("block and unblock") { $0.contains(.block) && $0.contains(.unblock) }
        model.report()
        await waitForCalls("report") { $0.contains(.report) }
        await waitUntil("the report notice") { model.requestNotice != nil }

        XCTAssertEqual(model.requestNotice, "Blocked and removed. Reports stay on this device for now.")
    }

    func testBlockingAPendingRequestReplacesThePanelWithTheBlockedLineAndUnblockRestoresIt() async throws {
        let conversation = try strangerRequest()
        let model = try await started(conversation)
        XCTAssertEqual(model.composerMode, .messageRequest)

        model.block()
        await waitForCalls("block") { $0.contains(.block) }
        // What LiveConversationMessaging does after the PUT answered 2xx: only the block flag changes, the request
        // stays pending.
        try XCTUnwrap(conversations).setBlocked(true, conversationID: conversation)

        await waitUntil("the blocked line replaces the request panel") { model.composerMode == .blocked }
        XCTAssertNil(model.requestNotice, "a successful block shows no failure")

        model.unblock()
        await waitForCalls("unblock") { $0.contains(.unblock) }
        try XCTUnwrap(conversations).setBlocked(false, conversationID: conversation)

        await waitUntil("the request panel returns") { model.composerMode == .messageRequest }
        XCTAssertEqual(messaging.calls, [.block, .unblock], "nothing was viewed or accepted along the way")
    }

    func testABlockedChatShowsTheBlockedLineAndOffersNoMenuActions() async throws {
        let model = try await started()
        try XCTUnwrap(conversations).setBlocked(true, conversationID: ConversationFixture.conversationID)

        await waitUntil("blocked") { model.composerMode == .blocked }
        model.react(messageID: ConversationFixture.callMeID, emoji: "👍")
        model.togglePin(messageID: ConversationFixture.callMeID)
        model.unblock()

        await waitForCalls("unblock") { $0.contains(.unblock) }
        XCTAssertEqual(messaging.calls, [.unblock], "no reaction or pin reaches a blocked peer")
    }
}

/// Thrown (after an `XCTFail`) when a fixture step yields the wrong outcome, so the test fails rather than skips.
private struct UnexpectedOutcome: Error, CustomStringConvertible {
    let description: String
}

/// A thread-safe Bool the competing-write test reads from the main actor while a background write sets it.
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool

    init(_ value: Bool) {
        stored = value
    }

    var value: Bool {
        lock.withLock { stored }
    }

    func set(_ value: Bool) {
        lock.withLock { stored = value }
    }
}
