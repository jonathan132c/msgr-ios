import Foundation
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrNotificationService
import MsgrSecurity
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-33.10-IOS AC5, the notification half, through the extension's production entry point
/// (`NotificationServiceCore.didReceive` → `ExtensionDelivery.run` → `rewrite`) and the app's own banner path: for a
/// chat the other side requires screenshot blocking in, while this device allows screenshots, the notification
/// carries NO title, NO sender and NO text — "New message", a fixed thread and the tap route only — even with
/// previews on and the app lock off (where the pre-fix code showed "Mara" and the text). An unreadable preference
/// counts as locked.
@MainActor
final class ScreenshotLockNotificationTests: XCTestCase {
    private let secret = "the private words"

    private struct Run {
        let delivered: UNNotificationContent
        let reasons: [NotificationBodyReason]
        let fixture: VoIPPushFixture
        let conversation: String
    }

    /// Alice's text reaches Bob's extension; `requirement` is Alice's requirement of Bob (stored in the chat) and
    /// `blockScreenshots` Bob's device setting; previews are ON and the app lock OFF, so only the lock can hide the
    /// text.
    private func deliver(
        requirement: Bool,
        blockScreenshots: Bool,
        breakPreference: Bool = false
    ) async throws -> Run {
        let fixture = try await VoIPPushFixture()
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let preferences = PreferencesStore(database: fixture.bob.database)
        var current = try preferences.read()
        current.blockScreenshots = blockScreenshots
        try preferences.write(current)
        let conversation = try harness.titleConversation("Mara")
        if requirement {
            try MessageStore(database: fixture.bob.database).applyScreenshotPolicy(
                peerAci: fixture.aliceAci, on: true, timestamp: 1, guid: "policy", receivedAt: 1
            )
        }
        try await fixture.serve([fixture.sealedText(secret)])
        if breakPreference {
            try await fixture.bob.database.queue.write { db in try db.execute(sql: "DELETE FROM preferences") }
        }
        let recorder = BodyReasonRecorder()
        var environment = harness.environment
        environment.recordBodyReason = { recorder.record($0) }
        let delivered = await harness.deliver(to: NotificationServiceCore(environment: environment))
        return try Run(
            delivered: XCTUnwrap(delivered, "the extension handed back nothing"),
            reasons: recorder.recorded,
            fixture: fixture,
            conversation: conversation
        )
    }

    private func assertLockedContent(_ run: Run, file: StaticString = #filePath, line: UInt = #line) throws {
        let content = run.delivered
        XCTAssertEqual(content.title, "", "a locked chat's notification named something", file: file, line: line)
        XCTAssertEqual(content.subtitle, "", file: file, line: line)
        XCTAssertEqual(content.body, "New message", file: file, line: line)
        XCTAssertEqual(content.threadIdentifier, NotificationPayload.lockedThread, file: file, line: line)
        XCTAssertNotEqual(content.threadIdentifier, "Mara", file: file, line: line)
        let leaks = visibleStrings(of: content).filter { $0.contains(secret) || $0.contains("Mara") }
        XCTAssertEqual(leaks, [], "the notification leaked the chat's name or text", file: file, line: line)
        let storedID = try run.fixture.messages.snapshot(conversationID: run.conversation).messages.last?.id
        XCTAssertEqual(
            content.userInfo[NotificationPayload.localMessageIDKey] as? String, storedID,
            "the tap route is kept", file: file, line: line
        )
        XCTAssertEqual(content.userInfo.count, 1, "only the local tap route is carried", file: file, line: line)
        XCTAssertEqual(run.reasons.map(\.token), [.screenshotLocked], file: file, line: line)
        assertOnlyFixedTokens(run.reasons, plantedAbsent: [secret, "Mara", run.conversation], file: file, line: line)
    }

    func testALockedDirectChatShowsNewMessageWithNoSenderOrText() async throws {
        let run = try await deliver(requirement: true, blockScreenshots: false)
        defer { run.fixture.bob.remove() }

        try assertLockedContent(run)
    }

    /// Fail closed: with the requirement applying, a preference that cannot be read is locked.
    func testAnUnreadablePreferenceIsLocked() async throws {
        let run = try await deliver(requirement: true, blockScreenshots: false, breakPreference: true)
        defer { run.fixture.bob.remove() }

        try assertLockedContent(run)
    }

    /// Control: Block screenshots ON unlocks it, so the gated text and the title show as they always did.
    func testBlockScreenshotsOnShowsTheTextAsBefore() async throws {
        let run = try await deliver(requirement: true, blockScreenshots: true)
        defer { run.fixture.bob.remove() }

        XCTAssertEqual(run.delivered.title, "Mara")
        XCTAssertEqual(run.delivered.body, secret)
        XCTAssertEqual(run.reasons.map(\.token), [.textShown])
    }

    func testAChatWithoutARequirementIsUnchanged() async throws {
        let run = try await deliver(requirement: false, blockScreenshots: false)
        defer { run.fixture.bob.remove() }

        XCTAssertEqual(run.delivered.title, "Mara")
        XCTAssertEqual(run.delivered.body, secret)
        XCTAssertEqual(run.reasons.map(\.token), [.textShown])
    }

    /// A group whose admins' flag is on is locked the same way (a hand-built stored message, through `rewrite`).
    func testALockedGroupMessageRewritesToTheContentFreeNotification() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenshotLockGroup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let groupID = "00000000-0000-4000-8000-0000000000aa"
        let conversation = try GroupStore(database: database).save(
            GroupRecord(id: groupID, key: nil, revision: 1, name: "Tenants", blockScreenshotters: true)
        )
        let messageID = UUID().uuidString.lowercased()
        try ConversationStore(database: database).insertMessage(
            NewMessage(
                id: messageID, conversationID: conversation, timestamp: 1, body: secret,
                senderAci: "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f", direction: .incoming
            )
        )
        let preferences = PreferencesStore(database: database)
        try preferences.writeMessagePreviews(true)
        var current = try preferences.read()
        current.blockScreenshots = false
        current.appLock = false
        try preferences.write(current)

        let messages = MessageStore(database: database)
        let rewrite = try XCTUnwrap(
            ExtensionDelivery.rewrite(for: [messageID], messages: messages, preferences: preferences)
        )

        XCTAssertTrue(rewrite.isLocked)
        XCTAssertNil(rewrite.preview)
        XCTAssertEqual(rewrite.title, "")
        XCTAssertEqual(rewrite.messageID, messageID)
        XCTAssertEqual(rewrite.reason.token, .screenshotLocked)

        current.blockScreenshots = true
        try preferences.write(current)
        let unlocked = try XCTUnwrap(
            ExtensionDelivery.rewrite(for: [messageID], messages: messages, preferences: preferences)
        )
        XCTAssertFalse(unlocked.isLocked)
        XCTAssertEqual(unlocked.preview, secret)
    }

    // MARK: - The content builders

    func testTheLockedBuilderWritesNoNameAndNoText() {
        let content = UNMutableNotificationContent()
        MessageNotificationContent.applyLocked(to: content, messageID: "m-1")

        XCTAssertEqual(content.title, "")
        XCTAssertEqual(content.subtitle, "")
        XCTAssertEqual(content.body, "New message")
        XCTAssertEqual(content.threadIdentifier, NotificationPayload.lockedThread)
        XCTAssertEqual(content.userInfo[NotificationPayload.localMessageIDKey] as? String, "m-1")
        XCTAssertEqual(content.userInfo.count, 1)
    }

    /// The app's local banner builder: the empty title (a real one is never empty) is the locked marker, so even a
    /// preview passed by mistake never reaches the content.
    func testTheLocalBannerBuilderTreatsTheEmptyTitleAsLocked() {
        let content = LocalMessageNotifier.content(
            title: NotificationPayload.lockedTitle, preview: secret, messageID: "m-2", silent: true
        )

        XCTAssertEqual(content.title, "")
        XCTAssertEqual(content.body, "New message")
        XCTAssertEqual(content.threadIdentifier, NotificationPayload.lockedThread)
        XCTAssertFalse(visibleStrings(of: content).contains { $0.contains(secret) })
        let normal = LocalMessageNotifier.content(title: "Mara", preview: secret, messageID: "m-3", silent: true)
        XCTAssertEqual(normal.title, "Mara")
        XCTAssertEqual(normal.body, secret)
        XCTAssertEqual(NotificationPayload.title(from: "  "), "Unknown", "a real title is never empty")
    }

    // MARK: - The app's banner

    private func appBanner(
        blockScreenshots: Bool
    ) async throws -> (notifier: RecordingNotifier, fixture: VoIPPushFixture) {
        let fixture = try await VoIPPushFixture()
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let preferences = PreferencesStore(database: fixture.bob.database)
        var current = try preferences.read()
        current.blockScreenshots = blockScreenshots
        try preferences.write(current)
        _ = try harness.titleConversation("Mara")
        try MessageStore(database: fixture.bob.database).applyScreenshotPolicy(
            peerAci: fixture.aliceAci, on: true, timestamp: 1, guid: "policy", receivedAt: 1
        )
        try await fixture.serve([fixture.sealedText(secret)])
        let notifier = RecordingNotifier()
        let stored = try await harness.appDelivery(notifier: notifier, previews: true, appLock: false).handlePush()
        XCTAssertTrue(stored)
        return (notifier, fixture)
    }

    func testTheAppsBackgroundBannerOfALockedChatNamesNobodyAndShowsNoText() async throws {
        let (notifier, fixture) = try await appBanner(blockScreenshots: false)
        defer { fixture.bob.remove() }

        XCTAssertEqual(notifier.titles, [NotificationPayload.lockedTitle])
        XCTAssertEqual(notifier.previews, [nil], "a locked chat's banner carried text")
    }

    func testTheAppsBackgroundBannerOfAnUnlockedChatIsUnchanged() async throws {
        let (notifier, fixture) = try await appBanner(blockScreenshots: true)
        defer { fixture.bob.remove() }

        XCTAssertEqual(notifier.titles, ["Mara"])
        XCTAssertEqual(notifier.previews, [secret])
    }
}
