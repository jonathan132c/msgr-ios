import Foundation
@testable import MsgrAppShell
@testable import MsgrNotificationService
import MsgrSecurity
import MsgrSettingsFeature
@testable import MsgrStorage
import XCTest

/// MSGR-4.33-IOS: the ticket's "show-notification setting" is "Show message text" (`preferences.message_previews`).
/// Its registered default is the store's own: `v7_preferences` seeds the one `id = 1` row and `v12_message_previews`
/// declares the column `NOT NULL DEFAULT 1`, so a never-set store reads ON and an explicit choice is never rewritten by
/// a later launch's migrator. These cases pin that path end to end — the encrypted store, the app's
/// `PrivacyPreferencesCache`, the Notifications screen's `NotificationSetupModel` (wired as
/// `AppEnvironment.makeNotificationSetup` wires it) and the extension's `NotificationPreviewGate` input. The unreadable
/// side stays fail-closed OFF and keeps its own pins (`testAnUnreadableStoreReadsOffAtBothEnds`,
/// `NotificationSetupModelTests.testAnUnreadableChoiceShowsOff`,
/// `PreferencesStoreTests.testAMissingRowIsNeverReadAsOn`).
@MainActor
final class NotificationPreviewDefaultTests: XCTestCase {
    private let secret = "See you at eight"
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Opens (or reopens — the registered migrator runs again) the encrypted store at the test's one path.
    private func openDatabase(keychain: InMemoryKeychain) throws -> MsgrDatabase {
        try MsgrDatabase.open(at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: keychain)
    }

    /// The Notifications screen's switch over the app's cache, exactly as `makeNotificationSetup` builds it.
    private func makeToggle(over database: MsgrDatabase) -> NotificationSetupModel {
        NotificationSetupModel(
            authorizer: ScriptedAuthorizer(.authorized),
            previews: PrivacyPreferencesCache(database: LaunchDatabase { database }),
            openSettings: {}
        )
    }

    // MARK: AC1

    /// A store nobody ever wrote "Show message text" to: the effective value, the switch and the extension's rewrite
    /// all read ON.
    func testANeverSetStoreReadsOnForTheEffectiveValueAndTheToggle() throws {
        let database = try openDatabase(keychain: InMemoryKeychain())
        let store = PreferencesStore(database: database)

        let toggle = makeToggle(over: database)

        XCTAssertTrue(try store.readMessagePreviews(), "the registered default is ON")
        XCTAssertTrue(toggle.showsMessageText, "the switch shows the registered default")
        XCTAssertTrue(toggle.offersPreviewSetting)
        XCTAssertNil(toggle.previewFailure, "a never-set value is the default, not a load failure")

        let conversation = try ConversationStore(database: database)
            .openOrCreateDirectConversation(aci: UUID().uuidString.lowercased())
        let messageID = UUID().uuidString.lowercased()
        try ConversationStore(database: database).insertMessage(NewMessage(
            id: messageID, conversationID: conversation, timestamp: 1000, body: secret, direction: .incoming
        ))
        let rewrite = try XCTUnwrap(ExtensionDelivery.rewrite(
            for: [messageID], messages: MessageStore(database: database), preferences: store
        ))
        XCTAssertEqual(rewrite.preview, secret, "delivery obeys the registered default")
    }

    // MARK: AC2

    /// The user turns the switch OFF; the next launch (same file, migrator re-run with `DEFAULT 1` registered) still
    /// reads OFF through a fresh cache and switch — the default never overwrites an explicit choice.
    func testAnExplicitOffSurvivesALaunchWithTheDefaultRegistered() throws {
        let keychain = InMemoryKeychain()
        let first = try openDatabase(keychain: keychain)
        let toggle = makeToggle(over: first)
        XCTAssertTrue(toggle.showsMessageText)

        toggle.setShowsMessageText(false)
        XCTAssertNil(toggle.previewFailure, "the explicit choice was saved")
        try first.close()

        let relaunched = try openDatabase(keychain: keychain)
        let relaunchedToggle = makeToggle(over: relaunched)

        XCTAssertFalse(try PreferencesStore(database: relaunched).readMessagePreviews(), "the default overwrote OFF")
        XCTAssertFalse(relaunchedToggle.showsMessageText, "the switch lost the explicit OFF on relaunch")
        XCTAssertNil(relaunchedToggle.previewFailure)
    }
}
