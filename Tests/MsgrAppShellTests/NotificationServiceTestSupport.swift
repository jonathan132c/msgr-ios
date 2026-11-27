import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
import MsgrNotificationService
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import UserNotifications
import XCTest

/// MSGR-4.21-IOS: the Notification Service Extension's entry point over Bob's fixture (the `VoIPPushFixture` device):
/// Bob's fixture directory is the App Group container (his `msgr.sqlite` is there), his in-memory Keychain carries the
/// registration as `CredentialStore` writes it, and the relay is his stub server. The extension opens its OWN
/// connection to that file — as the real second process does.
@MainActor
struct NotificationServiceHarness {
    static let alertPayload: [AnyHashable: Any] = [
        "aps": ["alert": ["title": "msgr", "body": "New message"], "sound": "default", "mutable-content": 1],
        "msgr.remote-alert": true,
    ]

    /// MSGR-4.24-IOS: the relay's real alert push (msgr-server push-sender.ts) carries BOTH `mutable-content` and
    /// `content-available`, so the same push starts this extension AND wakes the app.
    static let relayPayload: [AnyHashable: Any] = [
        "aps": [
            "alert": ["title": "msgr", "body": "New message"], "sound": "default",
            "mutable-content": 1, "content-available": 1,
        ],
        "msgr.remote-alert": true,
    ]

    let fixture: VoIPPushFixture
    var lockTimeout: Duration = .seconds(5)
    var containerAvailable = true
    /// MSGR-4.27-IOS: the app's banners the extension sees on screen (none unless a test puts some there).
    var appBanners: any AppBannerReplacing = NoAppBanners()

    init(fixture: VoIPPushFixture) throws {
        self.fixture = fixture
        let credential = fixture.bob.credential
        let stored: [String: Any] = [
            "aci": credential.aci, "deviceId": credential.deviceId, "password": credential.password,
        ]
        try fixture.bob.keychain.set(JSONSerialization.data(withJSONObject: stored), for: .deviceCredential)
    }

    /// Stores "Show message text" and the App lock flag as the Notifications / Privacy screens leave them.
    func storeSettings(previews: Bool, appLock: Bool) throws {
        let store = PreferencesStore(database: fixture.bob.database)
        var preferences = PrivacyPreferences.defaults
        preferences.appLock = appLock
        try store.write(preferences)
        try store.writeMessagePreviews(previews)
    }

    /// Names Bob's conversation with Alice (the title a notification shows).
    func titleConversation(_ title: String) throws -> String {
        let conversation = try ConversationStore(database: fixture.bob.database)
            .openOrCreateDirectConversation(aci: fixture.aliceAci)
        try fixture.bob.database.queue.write { db in
            try db.execute(sql: "UPDATE conversations SET title = ? WHERE id = ?", arguments: [title, conversation])
        }
        return conversation
    }

    var environment: NotificationServiceEnvironment {
        let root = fixture.bob.directory
        let client = fixture.bob.server.client
        let available = containerAvailable
        return NotificationServiceEnvironment(
            containerRoot: {
                guard available else { throw MsgrStorageError.sharedContainerUnavailable }
                return root
            },
            keychain: fixture.bob.keychain,
            makeClient: { _ in client },
            drainBudget: .seconds(20),
            lockTimeout: lockTimeout,
            // The harness runs the app and the extension in ONE test process, while GRDB's suspension is
            // process-wide: the extension's expiry must not suspend the simulated app's still-running wake.
            // ExtensionFailurePathTests pins the real stop → suspend → original order with its own recorder.
            suspendDatabase: {},
            resumeDatabase: {},
            appBanners: appBanners
        )
    }

    /// MSGR-4.24-IOS: Bob's backgrounded APP over the same store and relay — the other half of the race — with the
    /// production pull path, `newText` and the given stored settings.
    func appDelivery(
        notifier: any NewMessageNotifying,
        previews: Bool,
        appLock: Bool,
        onStored: @escaping @Sendable () -> Void = {}
    ) -> DeliveryModel {
        let bob = fixture.bob
        return DeliveryModel(
            client: bob.server.client,
            makeParts: { hooks in
                let store = MsgrSignalProtocolStore(database: bob.database, keychain: bob.keychain)
                let messages = MessageStore(database: bob.database)
                let processor = EnvelopeProcessor(
                    store: store, messages: messages,
                    sender: MessageSender(store: store, messages: messages, client: bob.server.client),
                    localAci: bob.credential.aci, localDeviceId: bob.credential.deviceId
                )
                return DeliveryModel.Parts(coordinator: DeliveryCoordinator(
                    processor: processor, messages: messages, client: bob.server.client,
                    afterDrain: hooks.afterDrain,
                    onNewText: { id in
                        onStored()
                        await hooks.onNewText(id)
                    },
                    onReaction: hooks.onReaction
                ), messages: messages)
            },
            notifier: notifier,
            sleep: { _ in },
            messagePreviews: { previews },
            storedAppLock: { appLock }
        )
    }

    /// The lock the extension takes, as the app's delivery would hold it.
    var appSideLock: CrossProcessLock {
        CrossProcessLock(url: SharedContainer.deliveryLockURL(in: fixture.bob.directory))
    }

    static func request(userInfo: [AnyHashable: Any] = alertPayload) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "msgr"
        content.body = NotificationPayload.genericBody
        content.sound = .default
        content.userInfo = userInfo
        return UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    }

    /// Runs the production `didReceive(_:withContentHandler:)` and waits (bounded) for its one content.
    func deliver(
        _ request: UNNotificationRequest = NotificationServiceHarness.request(),
        to core: NotificationServiceCore? = nil
    ) async -> UNNotificationContent? {
        let core = core ?? NotificationServiceCore(environment: environment)
        let delivered = DeliveredContent()
        let arrived = XCTestExpectation(description: "the extension handed back its content")
        core.didReceive(request) { content in
            delivered.set(content)
            arrived.fulfill()
        }
        _ = await XCTWaiter().fulfillment(of: [arrived], timeout: 30)
        return delivered.contents.first
    }

    /// `deliver`, failing the test when nothing was handed back.
    func deliverContent(
        _ request: UNNotificationRequest = NotificationServiceHarness.request()
    ) async throws -> UNNotificationContent {
        let content = await deliver(request)
        return try XCTUnwrap(content, "the extension handed back nothing")
    }
}

/// Every content a handler received (the extension must call it exactly once).
final class DeliveredContent: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [UNNotificationContent] = []

    func set(_ content: UNNotificationContent) {
        lock.withLock { received.append(content) }
    }

    var contents: [UNNotificationContent] {
        lock.withLock { received }
    }
}

/// MSGR-4.27-IOS: the notification center as the extension sees it — the app's banners (`post`, as the app's notifier
/// posted them) and what the extension removed. `onScreen` is what the user still sees of the app's banners.
final class ScreenAppBanners: AppBannerReplacing, @unchecked Sendable {
    private let lock = NSLock()
    private var posted: [String] = []
    private var removedIDs: [String] = []

    func post(_ messageIDs: [String]) {
        lock.withLock { posted.append(contentsOf: messageIDs) }
    }

    var onScreen: [String] {
        lock.withLock { posted }
    }

    var removed: [String] {
        lock.withLock { removedIDs }
    }

    func deliveredAppBannerMessageIDs() async -> [String] {
        lock.withLock { Array(posted.reversed()) }
    }

    func removeAppBanners(messageID: String) async {
        discardAppBanner(messageID: messageID)
    }

    func discardAppBanner(messageID: String) {
        lock.withLock {
            posted.removeAll { $0.lowercased() == messageID.lowercased() }
            removedIDs.append(messageID)
        }
    }
}

/// The original generic alert, unchanged: the relay's title and body, its marker, and no route of the extension's.
func assertIsOriginalAlert(
    _ content: UNNotificationContent?,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let content else {
        XCTFail("the extension delivered nothing", file: file, line: line)
        return
    }
    XCTAssertEqual(content.title, "msgr", file: file, line: line)
    XCTAssertEqual(content.body, NotificationPayload.genericBody, file: file, line: line)
    XCTAssertEqual(content.userInfo[NotificationPayload.remoteAlertMarker] as? Bool, true, file: file, line: line)
    XCTAssertNil(content.userInfo[NotificationPayload.localMessageIDKey], file: file, line: line)
}

/// MSGR-4.24-IOS: empty content with no alert, sound or metadata. This checks the handler's result, not whether iOS
/// suppresses it without the Notification Filtering entitlement (MSGR-4.27-IOS's device check).
func assertIsSilent(
    _ content: UNNotificationContent?,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let content else {
        XCTFail("the extension delivered nothing", file: file, line: line)
        return
    }
    XCTAssertEqual(content.title, "", file: file, line: line)
    XCTAssertEqual(content.subtitle, "", file: file, line: line)
    XCTAssertEqual(content.body, "", file: file, line: line)
    XCTAssertNil(content.sound, file: file, line: line)
    XCTAssertNil(content.badge, file: file, line: line)
    XCTAssertTrue(content.userInfo.isEmpty, "a silent completion carries no metadata", file: file, line: line)
}

/// Not the silent completion: a content iOS displays (the original alert or a rewrite).
func assertIsNotSilent(
    _ content: UNNotificationContent?,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard let content else {
        XCTFail("the extension delivered nothing", file: file, line: line)
        return
    }
    XCTAssertFalse(content.body.isEmpty, "a displayed notification has a body", file: file, line: line)
    XCTAssertNotNil(content.sound, "the relay's sound is kept", file: file, line: line)
}

/// Every place a notification could show text: title, subtitle, body, thread and metadata.
func visibleStrings(of content: UNNotificationContent) -> [String] {
    [content.title, content.subtitle, content.body, content.threadIdentifier]
        + content.userInfo.map { "\($0.key)=\($0.value)" }
}
