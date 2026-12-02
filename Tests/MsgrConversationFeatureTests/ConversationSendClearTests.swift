import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import Observation
import XCTest

/// MSGR-4.31-IOS: the composer is empty immediately after every send and stays empty once the sent message is in the
/// thread — for a single send, rapid consecutive sends and a send issued while the previous one is still in flight —
/// and text typed after initiating a send is never lost. Driven through the production `ConversationModel` over the
/// seeded Conversation artboard in a real encrypted temp database; sends really land in the store (`storeSentText`),
/// so "in the thread" is the stored, Sent row. The composer's VALUE (`draft` / `composerText`, what the field shows)
/// is asserted directly — never inferred from the Send button, which hides whenever the draft is blank. Every wait is
/// on an observed change, a recorded call or the held-send gate, bounded, never a sleep.
@MainActor
final class ConversationSendClearTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var directory: URL?
    private var model: ConversationModel?
    private var messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar).addingTimeInterval(3600))
    private let writes = SentTextWrites()

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationSendClearTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database),
            messages: messages,
            calendar: Self.calendar
        )
        let clock = clock
        let writes = writes
        messaging = RecordingMessaging { conversationID, body, messageID in
            // A send still running after tearDown writes nothing: its commit would race the database's removal or
            // SQLCipher's exit-time shutdown (a SIGSEGV after the last test passed).
            guard writes.begin() else { return }
            defer { writes.end() }
            let id = try messages.insertOutgoingText(
                conversationID: conversationID,
                body: body,
                quote: nil,
                timestamp: Int64((clock.now.timeIntervalSince1970 * 1000).rounded()),
                messageID: messageID
            ).id
            try messages.markSent(messageID: id)
        }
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
        messaging.textSends.releaseAll()
        model?.stop()
        model = nil
        let settled = expectation(description: "every sent text's store write finishes before removing the database")
        writes.close(fulfilling: settled)
        await fulfillment(of: [settled], timeout: 5)
        let drained = expectation(description: "all draft jobs finish before removing the database")
        DraftStoreQueue.run {} completion: { _ in drained.fulfill() }
        await fulfillment(of: [drained], timeout: 5)
        sleeper.cancelAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func opened() async throws -> ConversationModel {
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the conversation loads with its draft read") {
            model.phase == .ready && model.isDraftLoaded && !model.rows.isEmpty
        }
        return model
    }

    // MARK: - Single send

    func testTheComposerIsEmptyImmediatelyAfterSendAndOnceTheMessageIsInTheThread() async throws {
        let model = try await opened()
        type("On my way", into: model)
        XCTAssertTrue(model.canSend)

        model.send()
        assertEmpty(model, "right after the send was initiated")

        await waitForStoredRows(["On my way"], in: model)
        assertEmpty(model, "once the sent message appeared in the thread")
        XCTAssertEqual(messaging.calls.filter { $0 == .text(body: "On my way", quoteMessageID: nil) }.count, 1)
    }

    // MARK: - Rapid consecutive sends

    func testRapidConsecutiveSendsEachLeaveTheComposerEmpty() async throws {
        let model = try await opened()
        let bodies = [
            "Rapid one",
            "Rapid two https://example.com/plan ok",
            "Rapid three",
            "Rapid four",
        ]
        for body in bodies {
            type(body, into: model)
            model.send()
            assertEmpty(model, "right after sending \"\(body)\"")
        }
        // The link body armed MSGR-5.20-IOS's debounce, which its send cancelled; letting it elapse must not write.
        sleeper.release(LinkPreviewRules.autoGenerateDebounce)

        let allSent = expectation(description: "every body reached the messaging layer")
        // @Sendable: the fake evaluates it off the main actor when a later call lands. Each send's task hops off the
        // main actor before it records, so arrival order is not guaranteed and is not what this test pins.
        messaging.fulfill(allSent) { @Sendable calls in
            let sent = calls.compactMap { call -> String? in
                guard case let .text(body, _) = call else { return nil }
                return body
            }
            return sent.count == bodies.count && Set(sent) == Set(bodies)
        }
        await fulfillment(of: [allSent], timeout: 5)
        await waitForStoredRows(bodies, in: model)
        assertEmpty(model, "once every sent message appeared in the thread")
    }

    // MARK: - Send while the previous send is in flight

    func testASendIssuedWhileThePreviousIsInFlightClearsTheComposerAndKeepsLaterTyping() async throws {
        let model = try await opened()
        messaging.textSends.hold()
        type("First, still in flight", into: model)
        model.send()
        assertEmpty(model, "right after the first send")
        await messaging.textSends.waitUntilHeld(1)

        type("Typed after the first send", into: model)
        XCTAssertEqual(model.draft, "Typed after the first send", "text typed after initiating a send was lost")

        model.send()
        assertEmpty(model, "right after the second send, with the first still in flight")
        await messaging.textSends.waitUntilHeld(2)

        messaging.textSends.releaseOldest()
        messaging.textSends.releaseOldest()
        await waitForStoredRows(["First, still in flight", "Typed after the first send"], in: model)
        assertEmpty(model, "once both sent messages appeared in the thread")
        XCTAssertFalse(model.sendFailed)
    }

    func testAnInFlightSendThatThrowsNeverRefillsTheComposer() async throws {
        let model = try await opened()
        messaging.textSends.hold()
        type("This one will fail", into: model)
        model.send()
        await messaging.textSends.waitUntilHeld(1)

        messaging.textSends.releaseOldest(failing: true)
        await waitUntil("the failed send is reported") { model.sendFailed }
        assertEmpty(model, "after the in-flight send threw")
    }

    func testTextTypedAfterAFailingSendSurvivesItsFailure() async throws {
        let model = try await opened()
        messaging.textSends.hold()
        type("Doomed", into: model)
        model.send()
        await messaging.textSends.waitUntilHeld(1)
        type("Kept while it fails", into: model)

        messaging.textSends.releaseOldest(failing: true)
        await waitUntil("the failed send is reported") { model.sendFailed }
        XCTAssertEqual(model.draft, "Kept while it fails", "a failed send replaced text typed after it")
        XCTAssertFalse(model.rows.contains { $0.text == "Doomed" }, "the failed send's pending row stayed")
    }

    // MARK: - The field's stale re-commit (the intermittent trigger)

    /// The text view commits its pending input back through the binding after Send emptied the composer: the sent
    /// text, the sent text with the whitespace the trim removed, or the last word autocorrected on the way out.
    func testTheFieldsStaleRecommitOfTheSentTextIsRefused() async throws {
        let model = try await opened()
        let recommits = [
            ("On my way", "On my way"),
            ("Running late ", "Running late "),
            ("Running late", "Running late "),
            ("See you tomorow", "See you tomorrow"),
        ]
        for (sent, recommit) in recommits {
            model.draft = ""
            type(sent, into: model)
            model.send()
            model.composerText = recommit
            assertEmpty(model, "after the field re-committed \"\(recommit)\" for the sent \"\(sent)\"")
        }
    }

    func testRapidSendsWithARecommitAfterEachLeaveTheComposerEmpty() async throws {
        let model = try await opened()
        let bodies = ["Quick one", "Quick two", "Quick three"]
        for body in bodies {
            type(body, into: model)
            model.send()
            model.composerText = body
            assertEmpty(model, "after sending \"\(body)\" and its re-commit")
        }
        await waitForStoredRows(bodies, in: model)
        assertEmpty(model, "once every sent message appeared in the thread")
    }

    /// A refused re-commit leaves `draft` at "", so it changes no value — yet the field still shows the text it just
    /// committed. The refusal must still invalidate what the field's binding reads, so SwiftUI pushes "" back into it.
    func testARefusedRecommitInvalidatesTheFieldsBinding() async throws {
        let model = try await opened()
        type("On my way", into: model)
        model.send()
        let invalidated = LockedFlag()
        withObservationTracking {
            _ = model.composerText
        } onChange: {
            invalidated.set()
        }
        model.composerText = "On my way"
        assertEmpty(model, "after the refused re-commit")
        XCTAssertTrue(invalidated.isSet, "the refused re-commit left the field's binding valid, so it keeps the text")
    }

    func testTheFirstKeystrokeAfterASendAlwaysLands() async throws {
        let model = try await opened()
        type("On my way", into: model)
        model.send()
        model.composerText = "O"
        XCTAssertEqual(model.draft, "O")
        model.composerText = "On my way"
        XCTAssertEqual(model.draft, "On my way", "retyping the sent text after a keystroke was refused")
    }

    func testASingleCharacterIsNeverTreatedAsARecommit() async throws {
        let model = try await opened()
        type("k", into: model)
        model.send()
        model.composerText = "k"
        XCTAssertEqual(model.draft, "k", "a keystroke into the emptied composer was dropped")
    }

    func testOtherTextWrittenRightAfterASendIsApplied() async throws {
        let model = try await opened()
        type("See you soon", into: model)
        model.send()
        model.composerText = "Pasted something else"
        XCTAssertEqual(model.draft, "Pasted something else")
    }

    func testAPasteChangingOnlyTheLastWordToAnotherWordIsApplied() async throws {
        let model = try await opened()
        type("Meet at 5", into: model)
        model.send()
        model.composerText = "Meet at 6"
        XCTAssertEqual(model.draft, "Meet at 6", "a paste that only changed the last word was dropped")
    }

    func testTheSentTextWrittenAfterTheWindowIsApplied() async throws {
        let model = try await opened()
        type("On my way", into: model)
        model.send()
        clock.advance(seconds: ConversationModel.sendEchoWindow + 0.5)
        model.composerText = "On my way"
        XCTAssertEqual(model.draft, "On my way", "a deliberate re-entry after the window was refused")
    }

    func testAWriteEqualToTheEmptyComposerKeepsTheCheckArmed() async throws {
        let model = try await opened()
        type("On my way", into: model)
        model.send()
        model.composerText = ""
        model.composerText = "On my way"
        assertEmpty(model, "after an empty write followed by the re-commit")
    }
}

private extension ConversationSendClearTests {
    /// Types `text` the way the field does: one binding write per keystroke.
    func type(_ text: String, into model: ConversationModel) {
        for end in text.indices {
            model.composerText = String(text[...end])
        }
    }

    func assertEmpty(_ model: ConversationModel, _ note: String, line: UInt = #line) {
        XCTAssertEqual(model.draft, "", "the composer is not empty \(note)", line: line)
        XCTAssertEqual(model.composerText, "", "the field does not read empty \(note)", line: line)
        XCTAssertFalse(model.canSend, "Send is still offered \(note)", line: line)
    }

    func waitForStoredRows(_ bodies: [String], in model: ConversationModel) async {
        await waitUntil("every sent message is in the thread as a stored, Sent row") {
            bodies.allSatisfy { body in
                model.rows.contains { $0.kind == .outgoing && $0.text == body && $0.caption.hasSuffix("· Sent") }
            }
        }
    }
}

/// The fake's store writes for sent texts. Once closed, a write that has not begun is skipped and `close` waits on
/// its expectation for the ones already running, so no commit outlives the test's database.
private final class SentTextWrites: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    private var running = 0
    private var settled: XCTestExpectation?

    /// False once closed: the caller must not write.
    func begin() -> Bool {
        lock.withLock {
            guard !closed else { return false }
            running += 1
            return true
        }
    }

    func end() {
        let done = lock.withLock { () -> XCTestExpectation? in
            running -= 1
            guard running == 0 else { return nil }
            defer { settled = nil }
            return settled
        }
        done?.fulfill()
    }

    /// Refuses later writes and fulfils `expectation` once no write is running.
    func close(fulfilling expectation: XCTestExpectation) {
        let idle = lock.withLock { () -> Bool in
            closed = true
            guard running > 0 else { return true }
            settled = expectation
            return false
        }
        if idle {
            expectation.fulfill()
        }
    }
}

/// Set once from `withObservationTracking`'s `onChange`, which may run on any thread.
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.withLock { value }
    }

    func set() {
        lock.withLock { value = true }
    }
}
