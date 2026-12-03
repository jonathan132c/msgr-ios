import Foundation
@testable import MsgrAppShell
@testable import MsgrNotificationService
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-4.32-IOS: every closed-app shape the extension can hit, driven through the production rewrite path
/// (`NotificationServiceCore.didReceive` → `ExtensionDelivery.run` → `ExtensionDelivery.rewrite`, or `rewrite` itself
/// where a shape needs a hand-built row), reports exactly ONE fixed reason token whose body matches it — the text only
/// for "setting on, App lock off, text found", "New message" for every other — and hands its recorder nothing but
/// fixed tokens and error type names: the planted message text, title and identifiers never reach it.
@MainActor
final class ExtensionBodyReasonTests: XCTestCase {
    private let secret = "Planted text 7f3a"

    /// What one closed-app push handed back, and every reason its recorder received.
    private struct RecordedRun {
        let delivered: UNNotificationContent
        let reasons: [NotificationBodyReason]
        let fixture: VoIPPushFixture
        let conversation: String
    }

    /// Seals Alice's message with the settings stored on / off, applies `prepare`, and runs ONLY the extension.
    private func deliverRecording(
        _ prepare: (inout NotificationServiceHarness) throws -> Void = { _ in }
    ) async throws -> RecordedRun {
        let fixture = try await VoIPPushFixture()
        var harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        try await fixture.serve([fixture.sealedText(secret)])
        try prepare(&harness)
        let recorder = BodyReasonRecorder()
        var environment = harness.environment
        environment.recordBodyReason = { recorder.record($0) }
        let delivered = await harness.deliver(to: NotificationServiceCore(environment: environment))
        return try RecordedRun(
            delivered: XCTUnwrap(delivered, "the extension handed back nothing"),
            reasons: recorder.recorded,
            fixture: fixture,
            conversation: conversation
        )
    }

    /// Exactly one reason with `token`, and nothing the planted message could leak through.
    private func assertReason(
        _ run: RecordedRun,
        is token: NotificationBodyReason.Token,
        errorType: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertEqual(run.reasons.map(\.token), [token], "one reason per alert", file: file, line: line)
        if let errorType {
            XCTAssertEqual(run.reasons.first?.errorType, errorType, file: file, line: line)
        }
        let storedIDs = try run.fixture.messages.snapshot(conversationID: run.conversation).messages.map(\.id)
        let planted = [secret, "Mara", run.conversation, run.fixture.aliceAci] + storedIDs
        assertOnlyFixedTokens(run.reasons, plantedAbsent: planted, file: file, line: line)
    }

    /// A gated rewrite of the stored message (conversation title, its route) with `body`.
    private func assertRewrite(
        _ run: RecordedRun,
        body: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let storedID = try run.fixture.messages.snapshot(conversationID: run.conversation).messages.last?.id
        XCTAssertEqual(run.delivered.title, "Mara", "a rewrite, not the original alert", file: file, line: line)
        XCTAssertEqual(run.delivered.body, body, file: file, line: line)
        XCTAssertEqual(
            run.delivered.userInfo[NotificationPayload.localMessageIDKey] as? String, storedID, file: file, line: line
        )
    }

    // MARK: AC1 + AC2 through didReceive

    func testPreviewsOnLockOffAndTextFoundReportsTextShownWithTheText() async throws {
        let run = try await deliverRecording()
        defer { run.fixture.bob.remove() }

        try assertRewrite(run, body: secret)
        try assertReason(run, is: .textShown)
    }

    func testPreviewsOffReportsPreviewsOffWithNewMessage() async throws {
        let run = try await deliverRecording { harness in
            try harness.storeSettings(previews: false, appLock: false)
        }
        defer { run.fixture.bob.remove() }

        try assertRewrite(run, body: NotificationPayload.genericBody)
        try assertReason(run, is: .previewsOff)
    }

    func testAnUnreadableSettingReportsPreviewsUnreadableWithItsErrorType() async throws {
        let run = try await deliverRecording { harness in
            try harness.fixture.bob.database.queue.write { db in try db.execute(sql: "DELETE FROM preferences") }
        }
        defer { run.fixture.bob.remove() }

        try assertRewrite(run, body: NotificationPayload.genericBody)
        try assertReason(run, is: .previewsUnreadable, errorType: "MsgrStorageError")
    }

    func testAppLockOnReportsAppLockOnWithNewMessage() async throws {
        let run = try await deliverRecording { harness in
            try harness.storeSettings(previews: true, appLock: true)
        }
        defer { run.fixture.bob.remove() }

        try assertRewrite(run, body: NotificationPayload.genericBody)
        try assertReason(run, is: .appLockOn)
    }

    /// The setting reads on, but the whole-row read behind the App lock flag fails on an unrelated column holding a
    /// value this build does not know (written past the CHECK, as a newer build's value would be).
    func testAnUnreadableAppLockReportsAppLockUnreadableWithItsErrorType() async throws {
        let run = try await deliverRecording { harness in
            try harness.fixture.bob.database.queue.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
                try db.execute(sql: "UPDATE preferences SET find_by_number = 'unknown-value'")
                try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
            }
        }
        defer { run.fixture.bob.remove() }

        try assertRewrite(run, body: NotificationPayload.genericBody)
        try assertReason(run, is: .appLockUnreadable, errorType: "MsgrStorageError")
    }

    func testAStoreThatCannotOpenReportsStoreOpenFailedWithTheOriginalAlert() async throws {
        let run = try await deliverRecording { harness in
            try harness.fixture.bob.keychain.delete(.dbKey)
        }
        defer { run.fixture.bob.remove() }

        assertIsOriginalAlert(run.delivered)
        try assertReason(run, is: .storeOpenFailed, errorType: "MsgrStorageError")
    }

    func testNoContainerReportsStoreOpenFailedWithTheOriginalAlert() async throws {
        let run = try await deliverRecording { harness in
            harness.containerAvailable = false
        }
        defer { run.fixture.bob.remove() }

        assertIsOriginalAlert(run.delivered)
        try assertReason(run, is: .storeOpenFailed, errorType: "MsgrStorageError")
    }

    func testAnUnreadableRegistrationReportsKeychainUnavailableWithTheOriginalAlert() async throws {
        let run = try await deliverRecording { harness in
            try harness.fixture.bob.keychain.delete(.deviceCredential)
        }
        defer { run.fixture.bob.remove() }

        assertIsOriginalAlert(run.delivered)
        try assertReason(run, is: .keychainUnavailable, errorType: "registrationMissing")
    }

    /// iOS expires the extension while its drain is parked in `GET /messages`: one `drain-expired`, and the drain's
    /// late completion records nothing more.
    func testExpiryReportsDrainExpiredOnceWithTheOriginalAlert() async throws {
        let fixture = try await VoIPPushFixture()
        defer {
            fixture.bob.server.release(VoIPPushFixture.getMessages)
            fixture.bob.remove()
        }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        try await fixture.serve([fixture.sealedText(secret)])
        let parked = expectation(description: "the drain reached GET /messages")
        fixture.bob.server.hold(VoIPPushFixture.getMessages) { parked.fulfill() }
        let recorder = BodyReasonRecorder()
        var environment = harness.environment
        environment.recordBodyReason = { recorder.record($0) }
        let core = NotificationServiceCore(environment: environment)
        let delivered = DeliveredContent()
        let handed = expectation(description: "the original was handed back")

        core.didReceive(NotificationServiceHarness.request()) { content in
            delivered.set(content)
            handed.fulfill()
        }
        await fulfillment(of: [parked], timeout: 30)
        core.serviceExtensionTimeWillExpire()
        await fulfillment(of: [handed], timeout: 10)
        fixture.bob.server.release(VoIPPushFixture.getMessages)
        let finished = expectation(description: "the expired drain reached its terminal completion")
        Task {
            await core.waitForDelivery()
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 10)

        assertIsOriginalAlert(delivered.contents.first)
        XCTAssertEqual(recorder.recorded, [NotificationBodyReason(.drainExpired)])
        assertOnlyFixedTokens(recorder.recorded, plantedAbsent: [secret, fixture.aliceAci])
    }

    // MARK: AC1 + AC2 over the production rewrite with a hand-built row

    /// A stored message with no text a notification may show (blank after trimming): `text-absent`, "New message".
    func testNoTextForTheMessageReportsTextAbsent() async throws {
        let fixture = try await VoIPPushFixture()
        defer { fixture.bob.remove() }
        let harness = try NotificationServiceHarness(fixture: fixture)
        try harness.storeSettings(previews: true, appLock: false)
        let conversation = try harness.titleConversation("Mara")
        let messageID = UUID().uuidString.lowercased()
        try ConversationStore(database: fixture.bob.database).insertMessage(NewMessage(
            id: messageID, conversationID: conversation, timestamp: 1000, body: "   ", direction: .incoming
        ))

        let rewrite = try XCTUnwrap(ExtensionDelivery.rewrite(
            for: [messageID], messages: fixture.messages, preferences: PreferencesStore(database: fixture.bob.database)
        ))

        XCTAssertEqual(rewrite.reason, NotificationBodyReason(.textAbsent))
        XCTAssertEqual(body(of: rewrite), NotificationPayload.genericBody)
        assertOnlyFixedTokens([rewrite.reason], plantedAbsent: [messageID, conversation, "Mara"])
    }

    // MARK: the vocabulary itself

    /// Every token is lowercase kebab-case, and `decided` follows the gate's order: setting, then App lock, then text.
    func testTheReasonVocabularyIsFixedAndFollowsTheGatesOrder() {
        for token in NotificationBodyReason.Token.allCases {
            XCTAssertNotNil(token.rawValue.range(of: "^[a-z]+(-[a-z]+)*$", options: .regularExpression))
        }
        let unreadable = Result<Bool, MsgrStorageError>.failure(.corruptRecord)
        func decided(
            _ previews: Result<Bool, MsgrStorageError>,
            _ lock: Result<Bool, MsgrStorageError>,
            text: Bool
        ) -> NotificationBodyReason.Token {
            NotificationBodyReason.decided(previews: previews, appLock: lock, textFound: text, lookupError: nil).token
        }
        XCTAssertEqual(decided(unreadable, .success(true), text: true), .previewsUnreadable)
        XCTAssertEqual(decided(.success(false), unreadable, text: true), .previewsOff)
        XCTAssertEqual(decided(.success(true), unreadable, text: true), .appLockUnreadable)
        XCTAssertEqual(decided(.success(true), .success(true), text: true), .appLockOn)
        XCTAssertEqual(decided(.success(true), .success(false), text: false), .textAbsent)
        XCTAssertEqual(decided(.success(true), .success(false), text: true), .textShown)
        XCTAssertEqual(
            NotificationBodyReason.decided(
                previews: Result<Bool, MsgrStorageError>.success(true),
                appLock: Result<Bool, MsgrStorageError>.success(false),
                textFound: false, lookupError: MsgrStorageError.readFailed
            ),
            NotificationBodyReason(.textLookupFailed, errorType: "MsgrStorageError")
        )
    }

    private func body(of rewrite: NotificationRewrite) -> String {
        let content = UNMutableNotificationContent()
        MessageNotificationContent.apply(
            to: content, title: rewrite.title, preview: rewrite.preview, messageID: rewrite.messageID
        )
        return content.body
    }
}

/// What the extension handed its recorder, in order.
final class BodyReasonRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var reasons: [NotificationBodyReason] = []

    func record(_ reason: NotificationBodyReason) {
        lock.withLock { reasons.append(reason) }
    }

    var recorded: [NotificationBodyReason] {
        lock.withLock { reasons }
    }
}

/// MSGR-4.32-IOS AC2: each log line is `body-reason=<token> error=<type name|none>` and nothing planted appears in it.
func assertOnlyFixedTokens(
    _ reasons: [NotificationBodyReason],
    plantedAbsent planted: [String],
    file: StaticString = #filePath,
    line: UInt = #line
) {
    let tokens = NotificationBodyReason.Token.allCases.map(\.rawValue).joined(separator: "|")
    let pattern = "^body-reason=(\(tokens)) error=([A-Za-z_][A-Za-z0-9_]*|none)$"
    for reason in reasons {
        let message = reason.logMessage
        XCTAssertNotNil(
            message.range(of: pattern, options: .regularExpression), "not fixed tokens: \(message)",
            file: file, line: line
        )
        for value in planted where !value.isEmpty {
            XCTAssertFalse(message.contains(value), "the log line carries a planted value", file: file, line: line)
        }
    }
}
