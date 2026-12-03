import Foundation
@testable import MsgrAppShell
@testable import MsgrNotificationService
import MsgrSettingsFeature
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-4.32-IOS: the app swiped closed. Only the Notification Service Extension runs — no app wake stores the message
/// first, no in-app `PrivacyPreferencesCache`, no live `AppLockController` — so the extension's production path
/// (`NotificationServiceCore.didReceive` → `ExtensionDelivery.run`: `MsgrDatabase.openExisting`, the extension's
/// own drain and decrypt, a fresh `PreferencesStore`) decides the notification alone. Each case tells the two failure
/// shapes apart: a run failure is the ORIGINAL alert (title "msgr", no message id), a gated hide is the rewrite
/// (conversation title, "New message", the stored message id).
@MainActor
final class ExtensionClosedAppPreviewTests: XCTestCase {
    private let secret = "See you at eight"

    /// What one closed-app push handed back, over which fixture, for which conversation.
    private struct ClosedAppRun {
        let delivered: UNNotificationContent
        let fixture: VoIPPushFixture
        let conversation: String
    }

    /// Seals Alice's message, stores the settings as `prepare` leaves them, and runs ONLY the extension.
    private func deliverWithAppClosed(
        _ prepare: (NotificationServiceHarness) throws -> Void
    ) async throws -> ClosedAppRun {
        let fixture = try await VoIPPushFixture()
        let harness = try NotificationServiceHarness(fixture: fixture)
        try prepare(harness)
        let conversation = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText(secret)])
        let delivered = try await harness.deliverContent()
        return ClosedAppRun(delivered: delivered, fixture: fixture, conversation: conversation)
    }

    /// The rewrite of the message the extension itself stored: title, route and (only when allowed) the text.
    private func assertRewrite(
        _ content: UNNotificationContent,
        body: String,
        fixture: VoIPPushFixture,
        conversation: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let storedID = try XCTUnwrap(
            fixture.messages.snapshot(conversationID: conversation).messages.last?.id,
            "the extension stored the message", file: file, line: line
        )
        XCTAssertEqual(content.title, "Mara", "a rewrite, not the original alert", file: file, line: line)
        XCTAssertEqual(content.body, body, file: file, line: line)
        XCTAssertEqual(
            content.userInfo[NotificationPayload.localMessageIDKey] as? String, storedID, file: file, line: line
        )
    }

    // MARK: AC1

    /// Setting on, App lock off, the app closed: the extension's own rewrite shows the stored text.
    func testWithTheAppClosedTheExtensionShowsTheTextWhilePreviewsAreOnAndTheLockIsOff() async throws {
        let run = try await deliverWithAppClosed { harness in
            try harness.storeSettings(previews: true, appLock: false)
        }
        defer { run.fixture.bob.remove() }

        try assertRewrite(run.delivered, body: secret, fixture: run.fixture, conversation: run.conversation)
    }

    /// A store whose preferences row only the migrations and the Notifications screen ever wrote (the Privacy screen
    /// never saved): the extension still reads the toggle's value and the App lock flag.
    func testWithTheAppClosedARowOnlyTheToggleWroteShowsTheText() async throws {
        let run = try await deliverWithAppClosed { harness in
            try PreferencesStore(database: harness.fixture.bob.database).writeMessagePreviews(true)
        }
        defer { run.fixture.bob.remove() }

        try assertRewrite(run.delivered, body: secret, fixture: run.fixture, conversation: run.conversation)
    }

    /// Two closed-app launches in a row: the second message arrives over the session the first one established.
    func testWithTheAppClosedASecondMessageOverTheEstablishedSessionShowsItsText() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        // The stub answers each GET with the next queued page (the last one repeats): one page per extension launch.
        try await fixture.serve([fixture.sealedText("first")])
        try await fixture.serve([fixture.sealedText(secret)])

        let first = try await harness.deliverContent()
        let second = try await harness.deliverContent()

        XCTAssertEqual(first.body, "first")
        try assertRewrite(second, body: secret, fixture: fixture, conversation: conversation)
    }

    // MARK: AC2 (MSGR-4.10-IOS's fail-closed gate, unchanged)

    func testWithTheAppClosedPreviewsOffKeepNewMessage() async throws {
        let run = try await deliverWithAppClosed { harness in
            try harness.storeSettings(previews: false, appLock: false)
        }
        defer { run.fixture.bob.remove() }

        try assertRewrite(
            run.delivered, body: NotificationPayload.genericBody, fixture: run.fixture, conversation: run.conversation
        )
        XCTAssertFalse(visibleStrings(of: run.delivered).contains { $0.contains(secret) })
    }

    func testWithTheAppClosedAnEnabledAppLockKeepsNewMessage() async throws {
        let run = try await deliverWithAppClosed { harness in
            try harness.storeSettings(previews: true, appLock: true)
        }
        defer { run.fixture.bob.remove() }

        try assertRewrite(
            run.delivered, body: NotificationPayload.genericBody, fixture: run.fixture, conversation: run.conversation
        )
        XCTAssertFalse(visibleStrings(of: run.delivered).contains { $0.contains(secret) })
    }

    // MARK: AC3

    /// The Notifications screen's switch (over the app's `PrivacyPreferencesCache`, as `makeNotificationSetup` wires
    /// it) and the extension's gate input (a fresh `PreferencesStore` over the extension's own `openExisting`
    /// connection) read the ONE stored `message_previews` value through the same accessor: every flip of the switch is
    /// what a freshly opened switch shows AND what the closed-app rewrite obeys, with no other write.
    func testTheToggleAndTheExtensionGateReadTheSameStoredValue() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: false, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let messageID = UUID().uuidString.lowercased()
        try ConversationStore(database: fixture.bob.database).insertMessage(NewMessage(
            id: messageID, conversationID: conversation, timestamp: 1000, body: secret, direction: .incoming
        ))
        let appPreferences = PrivacyPreferencesCache(database: fixture.bob.launch)
        let toggle = NotificationSetupModel(
            authorizer: ScriptedAuthorizer(.authorized), previews: appPreferences, openSettings: {}
        )
        let extensionDatabase = try MsgrDatabase.openExisting(
            at: SharedContainer.databaseURL(in: fixture.bob.directory), keychain: fixture.bob.keychain
        )

        for isOn in [true, false, true] {
            toggle.setShowsMessageText(isOn)
            let reopened = NotificationSetupModel(
                authorizer: ScriptedAuthorizer(.authorized), previews: appPreferences, openSettings: {}
            )
            let gate = PreferencesStore(database: extensionDatabase)
            let rewrite = try XCTUnwrap(ExtensionDelivery.rewrite(
                for: [messageID], messages: MessageStore(database: extensionDatabase), preferences: gate
            ))

            XCTAssertEqual(reopened.showsMessageText, isOn, "the switch shows what is stored")
            XCTAssertEqual(try gate.readMessagePreviews(), isOn, "the extension's gate reads the same value")
            XCTAssertEqual(rewrite.preview, isOn ? secret : nil, "the closed-app rewrite obeys it")
        }
    }

    /// Shared fail-closed: with the preferences unreadable, the switch shows Off and the extension hides the text.
    func testAnUnreadableStoreReadsOffAtBothEnds() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let messageID = UUID().uuidString.lowercased()
        try ConversationStore(database: fixture.bob.database).insertMessage(NewMessage(
            id: messageID, conversationID: conversation, timestamp: 1000, body: secret, direction: .incoming
        ))
        try await fixture.bob.database.queue.write { db in try db.execute(sql: "DROP TABLE preferences") }

        let toggle = NotificationSetupModel(
            authorizer: ScriptedAuthorizer(.authorized),
            previews: PrivacyPreferencesCache(database: fixture.bob.launch),
            openSettings: {}
        )
        let rewrite = try XCTUnwrap(ExtensionDelivery.rewrite(
            for: [messageID], messages: fixture.messages, preferences: PreferencesStore(database: fixture.bob.database)
        ))

        XCTAssertFalse(toggle.showsMessageText)
        XCTAssertNil(rewrite.preview)
    }
}
