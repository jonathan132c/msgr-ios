import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import Observation
import XCTest

/// MSGR-4.13-IOS: the store and model layers of the conversation list under the in-place changes that relayout it
/// while a reader scrolls — the peer's typing row appearing and expiring, a delivery status moving, an attachment
/// placeholder changing — over the mixed long history (`ConversationFixture.seedMixedHistory`) in a real encrypted
/// temp database. Pins that every stored id stays in the store AND in `ConversationModel.rows`, exactly once and in
/// order, and that a change that touches no row does not re-publish what the list reads. Every wait is on the model's
/// own observed change or the sleeper's park, bounded.
@MainActor
final class ConversationRelayoutModelTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let artboardIDs = [
        ConversationFixture.systemID,
        ConversationFixture.questionID,
        ConversationFixture.replyID,
        ConversationFixture.callMeID,
    ]

    private var directory: URL?
    private var messages: MessageStore?
    private var history: ConversationFixture.MixedHistory?
    private var model: ConversationModel?
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar).addingTimeInterval(3600))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationRelayoutModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        let conversations = ConversationStore(database: database)
        try ConversationFixture.seed(conversations: conversations, messages: messages, calendar: Self.calendar)
        history = try ConversationFixture.seedMixedHistory(
            conversations: conversations,
            messages: messages,
            calendar: Self.calendar
        )
        self.messages = messages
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

    private var expectedIDs: [String] {
        Self.artboardIDs + (history?.ids ?? [])
    }

    private func started() async throws -> ConversationModel {
        let model = try XCTUnwrap(model)
        let count = expectedIDs.count
        model.start()
        await waitUntil("the mixed history loads") { model.phase == .ready && model.rows.count == count }
        return model
    }

    /// Every seeded id, in order and exactly once, in the store's snapshot and in the model's rows.
    private func assertEveryIDKept(_ model: ConversationModel, _ note: String, line: UInt = #line) throws {
        let messages = try XCTUnwrap(messages)
        let stored = try messages.snapshot(conversationID: ConversationFixture.conversationID).messages.map(\.id)
        XCTAssertEqual(stored, expectedIDs, "the store lost or reordered a message after \(note)", line: line)
        let rows = model.rows.map(\.id)
        XCTAssertEqual(rows, expectedIDs, "the model lost or reordered a row after \(note)", line: line)
        XCTAssertEqual(Set(rows).count, rows.count, "a row is listed twice after \(note)", line: line)
    }

    private func startTyping() throws {
        let messages = try XCTUnwrap(messages)
        let now = Int64((clock.now.timeIntervalSince1970 * 1000).rounded())
        try messages.apply(
            .typing(started: true),
            guid: "relayout-typing-\(UUID().uuidString)",
            sourceAci: ConversationFixture.peerAci,
            sourceDeviceId: 1,
            receivedAt: now
        )
    }

    // MARK: - The fixture

    func testTheMixedHistoryHasEveryRowShapeWithStableUniqueIDs() async throws {
        let model = try await started()
        let history = try XCTUnwrap(history)

        XCTAssertGreaterThanOrEqual(history.ids.count, 80, "MSGR-4.13-IOS asks for at least 80 messages")
        XCTAssertEqual(history.ids.first, ConversationFixture.mixedHistoryID(0))
        XCTAssertEqual(history.ids.last, ConversationFixture.mixedHistoryID(ConversationFixture.mixedHistoryCount - 1))
        XCTAssertEqual(history.pendingOutgoingID, history.ids.last, "the newest row is the pending outgoing one")
        XCTAssertEqual(history.attachmentIDs.count, ConversationFixture.mixedHistoryCount / 7)
        try assertEveryIDKept(model, "loading")

        let mixed = model.rows.dropFirst(Self.artboardIDs.count)
        for (index, row) in mixed.enumerated() {
            XCTAssertTrue(
                row.text.hasPrefix(ConversationFixture.mixedHistoryLabel(index)),
                "row \(index) does not carry its label: \(row.text)"
            )
        }
        XCTAssertTrue(mixed.contains { $0.kind == .system }, "no system row")
        XCTAssertTrue(mixed.contains { $0.kind == .outgoing && $0.text.contains("\n") }, "no multiline row")
        XCTAssertTrue(mixed.contains { $0.quoteAuthor == ConversationPresenter.selfName }, "no quoted reply")
        XCTAssertTrue(mixed.contains { !$0.attachments.isEmpty }, "no attachment placeholder")
        XCTAssertFalse(mixed.contains { $0.attachments.contains(where: \.isViewOnce) }, "a view-once file")
    }

    // MARK: - Typing (the cause demonstrated in the model layer)

    /// The typing indicator's snapshot and its 15 s expiry change no message, so nothing the message list reads may be
    /// re-published: `apply` assigns every field on each snapshot and relies on `@Observable` skipping an assignment of
    /// an equal `Equatable` value (Swift 6.2+). Pins that reliance — a field whose type stops being `Equatable`, or a
    /// presenter that stops being deterministic, would invalidate every realized row on each snapshot.
    func testTheTypingRowAppearingAndExpiringDoesNotRepublishTheRows() async throws {
        let model = try await started()
        XCTAssertNil(model.typingText, "the history's attachments cleared the artboard's typing")
        let republished = ChangeFlag()
        // Everything the message list's content reads: the rows and their gaps (MSGR-11.47-IOS), and in its closures
        // the composer mode (each row's menu), the phase and the pinned banner.
        withObservationTracking {
            _ = (model.rows, model.rowTopGaps, model.rowTimeLabels, model.composerMode, model.phase, model.pinnedBanner)
        } onChange: {
            republished.set()
        }
        let parked = expectation(description: "the 15 s typing expiry")
        sleeper.fulfill(parked, whenParked: .milliseconds(15000))

        try startTyping()
        await waitUntil("the typing row appears") { model.typingText != nil }
        XCTAssertFalse(republished.isSet, "the typing row's arrival re-published the unchanged list state")

        await fulfillment(of: [parked], timeout: 1)
        clock.advance(seconds: 15)
        sleeper.release(.milliseconds(15000))
        await waitUntil("the typing row expires") { model.typingText == nil }
        XCTAssertFalse(republished.isSet, "the typing row's expiry re-published the unchanged list state")
        try assertEveryIDKept(model, "the typing row appearing and expiring")
    }

    // MARK: - Row gaps (MSGR-11.47-IOS)

    /// The list reads each row's top gap from `ConversationModel.rowTopGaps`, derived once per snapshot instead of on
    /// every body pass: it always equals `ConversationStyle.messageListSpacing(rows:)` of the published rows (the
    /// MSGR-4.14-IOS kind gaps with the MSGR-34.2-IOS time rule over them), before and after an in-place status change.
    func testApplyingASnapshotPublishesTheRowGapsOnce() async throws {
        let model = try await started()
        let messages = try XCTUnwrap(messages)
        let history = try XCTUnwrap(history)

        let spacing = ConversationStyle.messageListSpacing(rows: model.rows) { _ in "label" }
        XCTAssertEqual(model.rowTopGaps.count, model.rows.count, "a row has no published gap")
        XCTAssertEqual(model.rowTopGaps, spacing.topGaps)
        XCTAssertEqual(Set(model.rowTimeLabels.keys), Set(spacing.labels.keys))
        XCTAssertEqual(model.rowTopGaps[ConversationFixture.systemID], 0, "the first row gains no gap above it")
        // MSGR-34.2-IOS: the first message sits under its day-and-time label, 20 pt below the system row.
        XCTAssertEqual(model.rowTopGaps[ConversationFixture.questionID], ConversationStyle.bubbleGap)
        XCTAssertEqual(
            model.rowTimeLabels[ConversationFixture.questionID],
            ConversationTimeLabel(text: "Today \u{00B7} 13:58", gapAbove: ConversationStyle.timeLabelGap)
        )

        try messages.markSent(messageID: history.pendingOutgoingID)
        await waitUntil("the status line reads Sent") {
            model.rows.first { $0.id == history.pendingOutgoingID }?.caption.hasSuffix("Sent") == true
        }
        let after = ConversationStyle.messageListSpacing(rows: model.rows) { _ in "label" }
        XCTAssertEqual(model.rowTopGaps, after.topGaps, "the published gaps drifted after a status change")
        XCTAssertEqual(Set(model.rowTimeLabels.keys), Set(after.labels.keys))
    }

    // MARK: - Status and attachment changes

    /// AC2 at the store and model layers: a delivery status change and an attachment placeholder changing state (and
    /// height) each reach the list — the changed row is re-published — while every id stays, once, in order.
    func testStatusAndAttachmentChangesKeepEveryRowOnceAndReachTheList() async throws {
        let model = try await started()
        let messages = try XCTUnwrap(messages)
        let history = try XCTUnwrap(history)

        try startTyping()
        await waitUntil("the typing row appears") { model.typingText != nil }
        try assertEveryIDKept(model, "the typing row appearing")

        let pending = try XCTUnwrap(model.rows.first { $0.id == history.pendingOutgoingID })
        XCTAssertFalse(pending.caption.contains("Sent"), "the pending row already reads Sent: \(pending.caption)")
        let statusReached = ChangeFlag()
        withObservationTracking {
            _ = model.rows
        } onChange: {
            statusReached.set()
        }
        try messages.markSent(messageID: history.pendingOutgoingID)
        await waitUntil("the status line reads Sent") {
            model.rows.first { $0.id == history.pendingOutgoingID }?.caption.hasSuffix("Sent") == true
        }
        XCTAssertTrue(statusReached.isSet, "a status change never reached the list")
        try assertEveryIDKept(model, "a delivery status change")

        let placeholder = try XCTUnwrap(history.attachmentIDs.first)
        let before = try XCTUnwrap(model.rows.first { $0.id == placeholder })
        XCTAssertEqual(before.attachments.first?.kind, .downloading)
        try messages.markFailed(messageID: placeholder, position: 0)
        await waitUntil("the placeholder changes") { model.rows.first { $0.id == placeholder } != before }
        XCTAssertEqual(try messages.attachments(messageID: placeholder).first?.state, .failed)
        XCTAssertEqual(model.rows.first { $0.id == placeholder }?.attachments.first?.kind, .unavailable)
        try assertEveryIDKept(model, "an attachment placeholder change")
    }

    /// AC3 at the model layer: leaving the screen (stop) and coming back (start) re-delivers every row; nothing is
    /// discarded or reloaded from scratch to recover.
    func testStoppingAndRestartingKeepsEveryRow() async throws {
        let model = try await started()
        model.stop()
        try assertEveryIDKept(model, "leaving the screen")
        model.start()
        await waitUntil("the restarted observation delivers") { model.phase == .ready }
        try assertEveryIDKept(model, "returning to the screen")
    }
}

/// Set once from an observation's `onChange` (any thread), read on the main actor.
private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.withLock { value }
    }

    func set() {
        lock.withLock { value = true }
    }
}
