import Foundation
@testable import MsgrAppShell
import MsgrCore
import MsgrDesign
@testable import MsgrStorage
import XCTest

/// MSGR-8.8-IOS: the Calls tab's presenter (each outcome's line, the chat list's time rule, the trusted name with its
/// "Unknown" fallback), its style tokens (44 pt minimum rows) and its model's live observation over a real encrypted
/// database.
@MainActor
final class CallHistoryModelTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func entry(
        _ outcome: CallOutcome,
        direction: CallDirection = .incoming,
        video: Bool = false,
        title: String? = "Mara Okafor",
        startedAt: Int64 = 1_800_000_000_000,
        connectedAt: Int64? = nil,
        endedAt: Int64? = nil
    ) -> CallHistoryEntry {
        CallHistoryEntry(
            id: "call",
            conversationID: "mara",
            title: title,
            direction: direction,
            video: video,
            startedAt: startedAt,
            connectedAt: connectedAt,
            endedAt: endedAt,
            outcome: outcome
        )
    }

    func testEveryOutcomeReadsAsItsKindDirectionAndResult() {
        XCTAssertEqual(CallHistoryPresenter.detail(for: entry(.missed)), "Missed voice call")
        XCTAssertEqual(CallHistoryPresenter.detail(for: entry(.missed, video: true)), "Missed video call")
        let long = entry(.completed, direction: .outgoing, video: true, connectedAt: 0, endedAt: 3_725_000)
        XCTAssertEqual(CallHistoryPresenter.detail(for: long), "Outgoing video call · 1:02:05")
        XCTAssertEqual(CallHistoryPresenter.detail(for: entry(.declined)), "Incoming voice call · Declined")
        XCTAssertEqual(
            CallHistoryPresenter.detail(for: entry(.unanswered, direction: .outgoing)),
            "Outgoing voice call · No answer"
        )
        let busy = entry(.busy, direction: .outgoing)
        XCTAssertEqual(CallHistoryPresenter.detail(for: busy), "Outgoing voice call · Busy")
        XCTAssertEqual(CallHistoryPresenter.detail(for: entry(.failed)), "Incoming voice call · Failed")
    }

    func testARowIsNamedByTheTitleOrUnknownAndDatedByTheChatListRule() {
        let presenter = CallHistoryPresenter(now: now, calendar: calendar, locale: Locale(identifier: "en_GB"))

        let today = presenter.row(for: entry(.missed))
        XCTAssertEqual(today.name, "Mara Okafor")
        XCTAssertEqual(today.initials, "MO")
        XCTAssertTrue(today.isMissed)
        XCTAssertEqual(today.timeLabel, "08:00")
        XCTAssertEqual(today.accessibilityLabel, "Mara Okafor, Missed voice call, 08:00")
        XCTAssertEqual(presenter.row(for: entry(.missed, title: "  ")).name, CallHistoryPresenter.unknownName)
        XCTAssertEqual(presenter.row(for: entry(.missed, title: nil)).name, "Unknown")
        XCTAssertEqual(presenter.row(for: entry(.completed, startedAt: 1_799_913_600_000)).timeLabel, "Yesterday")
    }

    /// MSGR-33.7-IOS review: the row is one VoiceOver element that ignores its children, so the avatar's dot is only
    /// announced through the row's own label.
    func testAFlaggedPeersRowLabelCarriesAllowsScreenshots() {
        let presenter = CallHistoryPresenter(now: now, calendar: calendar, locale: Locale(identifier: "en_GB"))
        let missed = entry(.missed)
        let flagged = CallHistoryEntry(
            id: missed.id,
            conversationID: missed.conversationID,
            title: missed.title,
            direction: missed.direction,
            video: missed.video,
            startedAt: missed.startedAt,
            connectedAt: nil,
            endedAt: nil,
            outcome: missed.outcome,
            peerScreenshotsAllowed: true
        )

        XCTAssertEqual(
            presenter.row(for: flagged).accessibilityLabel,
            "Mara Okafor, Missed voice call, 08:00, \(MsgrScreenshotWarningDot.label)"
        )
        XCTAssertFalse(presenter.row(for: missed).accessibilityLabel.contains(MsgrScreenshotWarningDot.label))
    }

    func testOnePresenterDatesEveryBucketWithItsOwnFormatters() {
        let presenter = CallHistoryPresenter(now: now, calendar: calendar, locale: Locale(identifier: "en_GB"))

        // 2027-01-15 08:00 UTC is a Friday: three days earlier is a Tuesday, ten days earlier 5 Jan.
        XCTAssertEqual(presenter.timeLabel(1_800_000_000_000), "08:00")
        XCTAssertEqual(presenter.timeLabel(1_800_000_000_000 - 3 * 86_400_000), "Tue")
        XCTAssertEqual(presenter.timeLabel(1_800_000_000_000 - 10 * 86_400_000), "5 Jan")
        XCTAssertEqual(presenter.timeLabel(1_800_000_000_000 - 3_600_000), "07:00")
    }

    func testAFailedLoadRecoversOnTryAgain() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let messages = MessageStore(database: fixture.database)
        let opens = OpenAttempts()
        let model = CallHistoryModel(makeStore: {
            guard opens.next() > 1 else { throw MsgrStorageError.couldNotOpenDatabase }
            return messages
        })
        model.start()
        defer { model.stop() }
        try await waitFor("the failure") { model.state == .failed }

        model.start()

        XCTAssertEqual(model.state, .loading)
        try await waitFor("the retried load") { model.state == .loaded }
        XCTAssertTrue(model.rows.isEmpty)
    }

    func testRowsAreAtLeastTheMinimumHitTargetAndUseOnlyDesignTokens() {
        XCTAssertGreaterThanOrEqual(CallHistoryStyle.rowHeight, MsgrMetric.minHitTarget)
        XCTAssertEqual(CallHistoryStyle.rowHeight, MsgrMetric.rowHeight)
        XCTAssertEqual(CallHistoryStyle.avatarSize, MsgrMetric.avatarSize)
    }

    func testTheModelShowsACallRecordedAfterItStarted() async throws {
        let fixture = try ShellFixture()
        defer { fixture.remove() }
        let peer = UUID().uuidString.lowercased()
        try ConversationStore(database: fixture.database).insertConversation(
            NewConversation(id: "mara", kind: .direct, title: "Mara Okafor", recipientAci: peer)
        )
        let messages = MessageStore(database: fixture.database)
        let model = CallHistoryModel(
            makeStore: { messages },
            now: { [now] in now },
            calendar: calendar,
            locale: Locale(identifier: "en_GB")
        )
        model.start()
        defer { model.stop() }
        try await waitFor("the empty history") { model.state == .loaded }
        XCTAssertTrue(model.rows.isEmpty)

        try messages.recordCall(CallHistoryRecord(
            callId: "call-1", peerAci: peer, direction: .incoming, video: true, startedAt: 1_800_000_000_000,
            outcome: .missed
        ))

        try await waitFor("the recorded call") { model.rows.count == 1 }
        XCTAssertEqual(model.rows.first?.detail, "Missed video call")
        XCTAssertEqual(model.rows.first?.name, "Mara Okafor")
    }

    func testAStoreThatCannotOpenIsFailed() async throws {
        let model = CallHistoryModel(makeStore: { throw MsgrStorageError.couldNotOpenDatabase })
        model.start()
        try await waitFor("the failure") { model.state == .failed }
        XCTAssertTrue(model.rows.isEmpty)
    }

    private func waitFor(_ what: String, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else {
                return XCTFail("timed out waiting for \(what)")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Counts `makeStore` calls across the detached open task.
private final class OpenAttempts: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}
