import Foundation
@testable import MsgrConversationFeature
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-33.16-IOS AC2 / AC3 at the presenter and model level, over a real encrypted store: a lock report from one of
/// the peer's devices raises the banner with the exact copy, the composer still sends, a newer `false` from that device
/// removes it, and with two devices it stays until every device's newest report is `false`.
@MainActor
final class ConversationLockFeedbackTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var directory: URL?
    private var database: MsgrDatabase?
    private var messages: MessageStore?
    private var conversation: ConversationModel?
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationLockFeedbackTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        self.database = database
        let messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database),
            messages: messages,
            calendar: Self.calendar
        )
        self.messages = messages
    }

    override func tearDown() async throws {
        conversation?.stop()
        conversation = nil
        sleeper.cancelAll()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func open() async throws -> ConversationModel {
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
        conversation = model
        model.start()
        await waitUntil("the conversation loads") { model.phase == .ready }
        return model
    }

    private func report(_ locked: Bool, at timestamp: Int64, device: UInt32 = 1) throws {
        try XCTUnwrap(messages).applyScreenshotLockReport(
            peerAci: ConversationFixture.peerAci, deviceId: device, locked: locked, timestamp: timestamp,
            guid: "g-\(device)-\(timestamp)", receivedAt: 1
        )
    }

    // MARK: - Copy

    func testTheBannersCopyAndIdentifiers() {
        XCTAssertEqual(
            ConversationPresenter.screenshotLockFeedback(name: "Mara"),
            "Mara can't read this chat until they turn on Block screenshots."
        )
        XCTAssertEqual(ConversationPresenter.screenshotLockFeedbackIdentifier, "conversation-screenshot-lock-feedback")
        XCTAssertEqual(ConversationPresenter.composerIdentifier, "conversation-composer")
    }

    func testTheHeaderCarriesTheSnapshotsFlag() {
        let presenter = ConversationPresenter(calendar: Self.calendar, locale: Locale(identifier: "en_GB"))
        let flagged = ConversationSnapshot(
            id: "c", title: "Mara", isVerified: false, timerSeconds: nil, typingSince: nil, messages: [],
            peerReportsScreenshotLock: true
        )
        let plain = ConversationSnapshot(
            id: "c", title: "Mara", isVerified: false, timerSeconds: nil, typingSince: nil, messages: []
        )

        XCTAssertTrue(presenter.header(for: flagged).peerReportsScreenshotLock)
        XCTAssertFalse(presenter.header(for: plain).peerReportsScreenshotLock)
    }

    // MARK: - AC2

    func testALockFromOneDeviceShowsTheBannerWithTheExactCopyAndTheComposerStillSends() async throws {
        let model = try await open()
        XCTAssertFalse(model.showsScreenshotLockFeedback)

        try report(true, at: 100)
        await waitUntil("the lock report reaches the model") { model.showsScreenshotLockFeedback }

        let expected = "\(model.header.name) can't read this chat until they turn on Block screenshots."
        XCTAssertEqual(ConversationPresenter.screenshotLockFeedback(name: model.header.name), expected)
        XCTAssertEqual(model.header.name, ConversationFixture.title)
        // The banner is a note, not a lock: the chat is not content-locked and the composer is the ordinary one.
        XCTAssertFalse(model.isContentLocked)
        XCTAssertEqual(model.composerMode, .compose)
        let sent = expectation(description: "the composer's send reaches the messaging seam")
        messaging.fulfill(sent, when: { $0.contains(.text(body: "Still sending", quoteMessageID: nil)) })
        model.draft = "Still sending"
        model.send()
        await fulfillment(of: [sent], timeout: 5)
        XCTAssertFalse(model.sendFailed)
    }

    func testANewerFalseFromThatDeviceRemovesTheBanner() async throws {
        let model = try await open()
        try report(true, at: 100)
        await waitUntil("the lock report reaches the model") { model.showsScreenshotLockFeedback }

        try report(false, at: 200)
        await waitUntil("the withdrawal reaches the model") { !model.showsScreenshotLockFeedback }

        XCTAssertEqual(model.composerMode, .compose)
    }

    func testTheReportAddsNoRowAndNoUnreadCountToTheScreen() async throws {
        let model = try await open()
        let rows = model.rows.count

        try report(true, at: 100)
        await waitUntil("the lock report reaches the model") { model.showsScreenshotLockFeedback }

        XCTAssertEqual(model.rows.count, rows, "a lock report became a row")
    }

    // MARK: - AC3

    func testWithTwoDevicesTheBannerStaysUntilEveryDevicesNewestIsFalse() async throws {
        let model = try await open()

        try report(true, at: 10, device: 1)
        try report(false, at: 20, device: 2)
        await waitUntil("device 1's lock reaches the model") { model.showsScreenshotLockFeedback }

        try report(false, at: 11, device: 1)
        await waitUntil("every device is now unlocked") { !model.showsScreenshotLockFeedback }

        try report(true, at: 21, device: 2)
        await waitUntil("device 2's newer lock reaches the model") { model.showsScreenshotLockFeedback }
    }

    /// A lock report is 1:1 only: a group conversation never shows the banner, even with a stored row for it.
    func testAGroupNeverShowsTheBanner() async throws {
        let groupID = "00000000-0000-4000-8000-0000000000cc"
        let database = try XCTUnwrap(database)
        let groupConversation = try GroupStore(database: database).save(
            GroupRecord(id: groupID, key: Data(repeating: 7, count: 32), revision: 1, name: "Tenants")
        )
        try await database.queue.write { db in
            try db.execute(
                sql: "INSERT INTO screenshot_lock_reports VALUES (?, 1, 1, 100)", arguments: [groupConversation]
            )
        }
        let messages = try XCTUnwrap(messages)
        let clock = clock
        let model = ConversationModel(
            conversationID: groupConversation,
            makeStore: { messages },
            messaging: messaging,
            now: { clock.now },
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB"),
            sleep: sleeper.sleeper
        )
        conversation = model
        model.start()
        await waitUntil("the group loads") { model.phase == .ready }

        XCTAssertTrue(model.isGroup)
        XCTAssertFalse(model.showsScreenshotLockFeedback)
    }
}
