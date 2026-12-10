import Foundation
import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import Observation
import XCTest

/// MSGR-4.6-IOS: `ConversationModel` over a real encrypted temp database seeded with the Conversation artboard
/// (`ConversationFixture`), a recording messaging fake, a hand-moved clock and a hand-released sleeper. Every wait is
/// on
/// the model's own observed change or the fake's recorded call, bounded (1 s by default; 10 s where a background
/// database write must round-trip through the store's observation).
@MainActor
final class ConversationModelTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var directory: URL?
    private var messages: MessageStore?
    private var conversations: ConversationStore?
    private var model: ConversationModel?
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationModelTests-\(UUID().uuidString)", isDirectory: true)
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
        model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: messaging,
            now: { clock.now },
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB"),
            sleep: sleeper.sleeper
        )
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        sleeper.cancelAll()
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

    private func waitForCalls(_ description: String, _ condition: @escaping ([RecordingMessaging.Call]) -> Bool) async {
        let expectation = expectation(description: description)
        messaging.fulfill(expectation, when: condition)
        await fulfillment(of: [expectation], timeout: 1)
    }

    // MARK: - The artboard

    func testTheSeededArtboardShowsHeaderBubblesQuoteStatusAndTyping() async throws {
        let model = try await started()

        XCTAssertEqual(model.header.name, "Mara Okafor")
        XCTAssertEqual(model.header.initials, "MO")
        XCTAssertFalse(model.header.isVerified)
        XCTAssertEqual(model.header.subtitle, "Disappears after 1 week", "the artboard's 1-week timer (MSGR-5.3-IOS)")
        XCTAssertEqual(model.rows.map(\.kind), [.system, .incoming, .outgoing, .incoming])
        XCTAssertEqual(model.rows[0].text, "You set disappearing messages to 1 week")
        XCTAssertEqual(model.rows[1].caption, "13:58")
        XCTAssertEqual(model.rows[2].text, "Yes, reading it now. Sending notes tonight.")
        XCTAssertEqual(model.rows[2].quoteAuthor, "Mara Okafor")
        XCTAssertEqual(model.rows[2].quoteText, "Did the draft agreement come through?")
        XCTAssertEqual(model.rows[2].caption, "14:02 · Read")
        XCTAssertEqual(model.rows[3].caption, "14:06")
        XCTAssertEqual(model.typingText, "Mara is typing")
        XCTAssertFalse(model.canSend)
    }

    func testAnOpenDisbandedConversationClearsItsRows() async throws {
        let model = try await started()
        let messages = try XCTUnwrap(messages)
        _ = try messages.applyDirectDisband(peer: ConversationFixture.peerAci, cutoff: Int64.max)
        await waitUntil("the removal reaches the open conversation") { model.conversationRemoved }
        XCTAssertTrue(model.rows.isEmpty)
    }

    func testABackgroundWriteReRendersTheList() async throws {
        let model = try await started()
        let messages = try XCTUnwrap(messages)
        DispatchQueue.global().async {
            _ = try? messages.apply(
                .text(timestamp: 1, body: "late", quote: nil),
                guid: "late",
                sourceAci: ConversationFixture.peerAci,
                sourceDeviceId: 1,
                receivedAt: 2
            )
        }
        await waitUntil("the background insert appears") { model.rows.count == 5 }
        XCTAssertNil(model.typingText, "a text from the peer clears their typing row")
    }

    /// MSGR-4.11-IOS AC3: the screen follows to the bottom only when `rows.last?.id` changes, so a message received
    /// for ANOTHER conversation must never reach the open conversation's rows. The foreign write is committed first,
    /// then one into the open conversation; once that one is the last row, every `rows.last?.id` the model ever held
    /// was the seeded last message or that one — never the foreign message.
    func testAMessageForAnotherConversationNeverChangesTheOpenConversationsLastRow() async throws {
        let model = try await started()
        let conversations = try XCTUnwrap(conversations)
        let seededLast = try XCTUnwrap(model.rows.last?.id)
        let lastIDs = LastRowRecorder(model)
        let base = Int64(ConversationFixture.artboardNow(calendar: Self.calendar).timeIntervalSince1970 * 1000)
        try conversations.insertConversation(
            NewConversation(id: "other", kind: .direct, title: "Other", recipientAci: "other-aci")
        )

        // Both writes run off the main actor and are awaited, so a failed insert fails the test with its own error
        // instead of surfacing as a wait timeout.
        try await Task.detached {
            try conversations.insertMessage(
                NewMessage(id: "foreign", conversationID: "other", timestamp: base + 1000, body: "elsewhere")
            )
            try conversations.insertMessage(
                NewMessage(
                    id: "observed",
                    conversationID: ConversationFixture.conversationID,
                    timestamp: base + 2000,
                    body: "here"
                )
            )
        }.value

        // The committed insert reaches the rows through the store's observation; bounded generously so a slow,
        // coverage-instrumented CI runner is not mistaken for a missing change.
        await waitUntil("the open conversation's insert is the last row", timeout: 10) {
            model.rows.last?.id == "observed"
        }
        XCTAssertFalse(model.rows.contains { $0.id == "foreign" }, "another conversation's message entered the rows")
        XCTAssertEqual(model.rows.count, 5, "only the open conversation's insert was added")
        XCTAssertFalse(lastIDs.seen.contains("foreign"), "the foreign message became the last row: \(lastIDs.seen)")
        XCTAssertTrue(
            lastIDs.seen.compactMap(\.self).allSatisfy { $0 == seededLast || $0 == "observed" },
            "the last row changed to something other than the open conversation's insert: \(lastIDs.seen)"
        )
    }

    // MARK: - Read receipts

    func testViewedIsReportedOnceWhileVisibleAndActiveAndNotWhileInactive() async throws {
        let model = try await started()

        model.isVisible = true
        model.draft = "probe"
        await waitForCalls("the probe's typing started") { $0.contains(.typing(.started)) }
        XCTAssertFalse(messaging.calls.contains(.viewed), "viewed while the app was inactive")

        model.isAppActive = true
        await waitForCalls("viewed") { $0.contains(.viewed) }
        model.isVisible = false
        model.isVisible = true
        model.send()
        await waitForCalls("the probe's text") { $0.contains(.text(body: "probe", quoteMessageID: nil)) }
        XCTAssertEqual(messaging.calls.filter { $0 == .viewed }.count, 1, "the same unread set was reported twice")
    }

    // MARK: - Undecryptable

    /// MSGR-4.7-IOS: an Undecryptable row appears with its Reset secure session action, and the action reaches the
    /// messaging seam for this conversation.
    func testAnUndecryptableRowOffersResetWhichReachesTheMessagingSeam() async throws {
        let model = try await started()
        let messages = try XCTUnwrap(messages)
        DispatchQueue.global().async {
            _ = try? messages.apply(
                .undecryptable(timestamp: 1),
                guid: "poison",
                sourceAci: ConversationFixture.peerAci,
                sourceDeviceId: 1,
                receivedAt: 2
            )
        }
        await waitUntil("the undecryptable row appears") { model.rows.contains { $0.action == .resetSecureSession } }
        let row = try XCTUnwrap(model.rows.first { $0.action == .resetSecureSession })
        XCTAssertEqual(row.text, "Undecryptable message")

        model.resetSecureSession()

        await waitForCalls("reset") {
            $0.contains(.resetSecureSession(conversationID: ConversationFixture.conversationID))
        }
    }

    // MARK: - Composer

    func testSwipeQuotesAndSendClearsDraftAndQuoteAndStopsTyping() async throws {
        let model = try await started()

        model.quote(messageID: ConversationFixture.questionID)
        XCTAssertEqual(model.quote?.author, "Mara Okafor")
        XCTAssertEqual(model.quote?.text, "Did the draft agreement come through?")
        model.quote(messageID: ConversationFixture.systemID)
        XCTAssertEqual(model.quote?.messageID, ConversationFixture.questionID, "a system row cannot be quoted")

        model.draft = "On it"
        XCTAssertTrue(model.canSend)
        await waitForCalls("typing started") { $0 == [.typing(.started)] }
        model.send()

        XCTAssertEqual(model.draft, "")
        XCTAssertNil(model.quote)
        await waitForCalls("the quoted text and typing stopped") { calls in
            calls.contains(.typing(.stopped))
                && calls.contains(.text(body: "On it", quoteMessageID: ConversationFixture.questionID))
        }
        XCTAssertEqual(messaging.calls.filter { $0 == .typing(.stopped) }.count, 1)
    }

    /// MSGR-11.14-IOS: a send that throws is surfaced (`sendFailed`), not swallowed, and the next send clears it.
    func testAFailedSendIsSurfacedAndClearedByTheNextSend() async throws {
        let model = try await started()
        XCTAssertFalse(model.sendFailed)

        messaging.failNextSendText()
        model.draft = "lost"
        model.send()
        await waitUntil("the failed send is surfaced") { model.sendFailed }
        XCTAssertTrue(messaging.calls.contains(.text(body: "lost", quoteMessageID: nil)))

        model.draft = "again"
        model.send()
        XCTAssertFalse(model.sendFailed, "the next send did not clear the failure")
        await waitForCalls("the retry is sent") { $0.contains(.text(body: "again", quoteMessageID: nil)) }
        XCTAssertFalse(model.sendFailed, "a successful send set sendFailed")
    }

    func testTypingStopsAfterFiveIdleSeconds() async throws {
        let model = try await started()
        let parked = expectation(description: "the 5 s idle timer")
        sleeper.fulfill(parked, whenParked: .seconds(5))

        model.draft = "x"
        await fulfillment(of: [parked], timeout: 1)
        clock.advance(seconds: 5)
        sleeper.release(.seconds(5))

        await waitForCalls("typing stopped") { $0 == [.typing(.started), .typing(.stopped)] }
    }

    func testIncomingTypingClearsAfterFifteenSeconds() async throws {
        let parked = expectation(description: "the 15 s typing expiry")
        sleeper.fulfill(parked, whenParked: .milliseconds(15000))
        let model = try await started()
        XCTAssertEqual(model.typingText, "Mara is typing")
        await fulfillment(of: [parked], timeout: 1)

        clock.advance(seconds: 15)
        sleeper.release(.milliseconds(15000))

        await waitUntil("the typing row clears") { model.typingText == nil }
    }

    // MARK: - Disappearing messages (MSGR-5.3-IOS)

    func testTheTimerModelStartsAtTheConversationsTimerAndSavesThroughMessaging() async throws {
        let model = try await started()
        let timer = model.makeTimerModel()
        XCTAssertEqual(timer.selectedSeconds, 604_800)
        XCTAssertEqual(timer.rows.first { $0.isSelected }?.label, "1 week")
        XCTAssertEqual(timer.backLabel, "Back to conversation")

        await timer.select(.preset(30))?.value

        XCTAssertEqual(
            messaging.calls.last,
            .setTimer(conversationID: ConversationFixture.conversationID, seconds: 30)
        )
        XCTAssertEqual(timer.selectedSeconds, 30)
    }

    /// MSGR-11.25-IOS: the peer changes the timer while the Timer screen is open; the open screen's selection follows
    /// the observed snapshot instead of going stale.
    func testAnOpenTimerScreenFollowsThePeersTimerChange() async throws {
        let model = try await started()
        let timer = model.makeTimerModel()
        XCTAssertEqual(timer.selectedSeconds, 604_800)
        let messages = try XCTUnwrap(messages)

        DispatchQueue.global().async {
            _ = try? messages.apply(
                .timerUpdate(timestamp: 3, expireTimerSeconds: 30),
                guid: "peer-timer",
                sourceAci: ConversationFixture.peerAci,
                sourceDeviceId: 1,
                receivedAt: 4
            )
        }

        await waitUntil("the open Timer screen shows the peer's 30 seconds") { timer.selectedSeconds == 30 }
        XCTAssertEqual(timer.rows.first { $0.isSelected }?.label, "30 seconds")
    }
}

/// The typing row's explicit stop (MSGR-4.17-IOS), in an extension for the class body's length limit.
extension ConversationModelTests {
    /// MSGR-4.17-IOS AC5 (XCTest half): a peer's explicit stop — applied through the real store, with the fixture clock
    /// NOT advanced, so this is not the 15 s expiry above — removes the typing row and cancels its expiry timeline
    /// rather than leaving it to fire; no new expiry is armed while the row is hidden, so nothing keeps updating.
    func testAPeerStopRemovesTheTypingRowAndStopsItsTimeline() async throws {
        let parked = expectation(description: "the 15 s typing expiry")
        sleeper.fulfill(parked, whenParked: .milliseconds(15000))
        let model = try await started()
        XCTAssertEqual(model.typingText, "Mara is typing")
        await fulfillment(of: [parked], timeout: 1)
        let cancelled = expectation(description: "the typing expiry is cancelled")
        sleeper.fulfill(cancelled, whenCancelled: .milliseconds(15000))

        let messages = try XCTUnwrap(messages)
        try messages.apply(
            .typing(started: false),
            guid: "peer-typing-stop",
            sourceAci: ConversationFixture.peerAci,
            sourceDeviceId: 1,
            receivedAt: Int64((clock.now.timeIntervalSince1970 * 1000).rounded())
        )

        await waitUntil("the stop removes the typing row") { model.typingText == nil }
        await fulfillment(of: [cancelled], timeout: 1)
        XCTAssertEqual(sleeper.parkedCount(.milliseconds(15000)), 1, "a new typing expiry was armed after the stop")

        // The cancelled expiry's time passing changes nothing: the row stays gone, and nothing re-arms.
        clock.advance(seconds: 15)
        sleeper.release(.milliseconds(15000))
        XCTAssertNil(model.typingText)
        XCTAssertEqual(sleeper.parkedCount(.milliseconds(15000)), 0, "the typing timeline kept rescheduling")
    }
}

/// Records `model.rows.last?.id` on every observed change of the rows (the input of the screen's new-last-message
/// follow), re-arming after each change.
@MainActor
private final class LastRowRecorder {
    private(set) var seen: [String?] = []
    private let model: ConversationModel

    init(_ model: ConversationModel) {
        self.model = model
        arm()
    }

    private func arm() {
        let last = withObservationTracking {
            model.rows.last?.id
        } onChange: { [weak self] in
            Task { @MainActor in self?.arm() }
        }
        seen.append(last)
    }
}
