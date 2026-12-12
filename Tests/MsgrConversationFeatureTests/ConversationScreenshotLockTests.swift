import Foundation
@testable import MsgrConversationFeature
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-33.10-IOS AC4 at the model level: the lock predicate's truth table (requirement × device preference × direct /
/// group), the lock card's copy, and that nothing is reported read while the card replaces the messages.
@MainActor
final class ConversationScreenshotLockTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var directory: URL?
    private var messages: MessageStore?
    private var conversation: ConversationModel?
    private let messaging = RecordingMessaging()
    private let sleeper = ManualSleeper()
    private let clock = TestNow(ConversationFixture.artboardNow(calendar: calendar))

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationScreenshotLockTests-\(UUID().uuidString)", isDirectory: true)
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

    private func peerPolicy(_ on: Bool, at timestamp: Int64) throws {
        try XCTUnwrap(messages).applyScreenshotPolicy(
            peerAci: ConversationFixture.peerAci, on: on, timestamp: timestamp, guid: "g-\(timestamp)", receivedAt: 1
        )
    }

    func testTheTruthTableLocksOnlyWhileTheRequirementAppliesAndScreenshotsAreAllowed() async throws {
        let model = try await open()
        XCTAssertFalse(model.screenshotRequirementApplies)
        XCTAssertFalse(model.isScreenshotLocked(blockScreenshots: false), "a chat without a requirement locked")
        XCTAssertFalse(model.isScreenshotLocked(blockScreenshots: true))

        try peerPolicy(true, at: 100)
        await waitUntil("the requirement reaches the model") { model.screenshotRequirementApplies }

        XCTAssertTrue(model.isScreenshotLocked(blockScreenshots: false))
        XCTAssertFalse(model.isScreenshotLocked(blockScreenshots: true), "Block screenshots on must unlock the chat")

        try peerPolicy(false, at: 200)
        await waitUntil("the withdrawal reaches the model") { !model.screenshotRequirementApplies }
        XCTAssertFalse(model.isScreenshotLocked(blockScreenshots: false))
    }

    /// The messages keep arriving and are stored while locked: the lock hides them, it never drops them.
    func testTheMessagesStayStoredWhileTheChatIsLocked() async throws {
        let model = try await open()
        let before = model.rows.count
        try peerPolicy(true, at: 100)
        await waitUntil("the requirement reaches the model") { model.screenshotRequirementApplies }

        XCTAssertEqual(model.rows.count, before, "the lock removed stored messages")
        XCTAssertGreaterThan(before, 0)
    }

    func testTheLockCardsCopy() {
        XCTAssertEqual(ConversationPresenter.screenshotLockTitle, "Screenshots are allowed on this device")
        XCTAssertEqual(ConversationPresenter.screenshotLockButton, "Turn on Block screenshots")
        XCTAssertEqual(
            ConversationPresenter.screenshotLockBody(name: "Mara Okafor", isGroup: false),
            "Mara Okafor only shares this chat with devices that block screenshots."
        )
        XCTAssertEqual(
            ConversationPresenter.screenshotLockBody(name: "Tenants", isGroup: true),
            "This group's admins only share it with devices that block screenshots."
        )
        XCTAssertEqual(ConversationPresenter.screenshotLockIdentifier, "conversation-screenshot-lock")
        XCTAssertEqual(ConversationPresenter.screenshotLockButtonIdentifier, "conversation-screenshot-lock-button")
    }

    /// While the card replaces the messages nothing is on screen to be read: no read receipt is reported, and
    /// unlocking reports what was missed.
    func testNoReadReportWhileLockedAndOneOnceUnlocked() async throws {
        let model = try await open()
        model.isContentLocked = true
        model.isVisible = true
        model.isAppActive = true

        XCTAssertTrue(model.reportedUnread.isEmpty, "a locked chat reported its messages read")
        XCTAssertFalse(messaging.calls.contains(.viewed))

        model.isContentLocked = false
        let viewed = expectation(description: "the viewed report")
        messaging.fulfill(viewed, when: { $0.contains(.viewed) })
        await fulfillment(of: [viewed], timeout: 5)
    }
}
