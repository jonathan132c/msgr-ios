import Foundation
@testable import MsgrShareExtension
import MsgrStorage
import XCTest

/// MSGR-28.1-IOS: a direct-share suggestion's conversation identifier resolved against a real encrypted store in a
/// throwaway App Group container, opened through the extension's production environment. Only a conversation the
/// picker would list goes direct; the App lock wins; every other doubt is the picker.
final class ShareIntentResolutionTests: XCTestCase {
    private var fixture: ShareExtensionFixture?

    override func setUpWithError() throws {
        fixture = try ShareExtensionFixture()
    }

    override func tearDownWithError() throws {
        fixture?.remove()
    }

    private func opener() throws -> ShareStoreOpener {
        let parts = try XCTUnwrap(fixture).parts
        return ShareStoreOpener(open: { parts })
    }

    func testAListedConversationGoesDirect() throws {
        let route = try ShareIntentResolution.route(identifier: ShareExtensionFixture.conversationID, opener: opener())

        XCTAssertEqual(route, .direct(ShareExtensionFixture.conversationID))
    }

    func testNoSuggestionIsThePickerAndOpensNothing() {
        let opens = OpenCount()
        let opener = ShareStoreOpener(open: {
            opens.increment()
            throw MsgrStorageError.databaseMissing
        })

        XCTAssertEqual(ShareIntentResolution.route(identifier: nil, opener: opener), .picker)
        XCTAssertEqual(ShareIntentResolution.route(identifier: "", opener: opener), .picker)
        XCTAssertEqual(opens.value, 0, "without a suggestion the picker's own load opens the store")
    }

    /// A conversation deleted (or never on this phone) since the donation: the picker, never a crash or a silent drop.
    func testAGoneConversationIsThePicker() throws {
        XCTAssertEqual(try ShareIntentResolution.route(identifier: "gone-conversation", opener: opener()), .picker)
    }

    func testABlockedConversationOrAMessageRequestIsThePicker() throws {
        let fixture = try XCTUnwrap(fixture)
        let conversations = ConversationStore(database: fixture.appDatabase)
        try conversations.insertConversation(NewConversation(
            id: "blocked", kind: .direct, title: "Blocked", recipientAci: "3b6f1f0a-5f43-4a43-9d7e-0f1d2c3b4a59"
        ))
        try conversations.setBlocked(true, conversationID: "blocked")
        try conversations.insertConversation(NewConversation(
            id: "request", kind: .direct, title: "Stranger", recipientAci: "4b6f1f0a-5f43-4a43-9d7e-0f1d2c3b4a59",
            isMessageRequest: true
        ))

        XCTAssertEqual(try ShareIntentResolution.route(identifier: "blocked", opener: opener()), .picker)
        XCTAssertEqual(try ShareIntentResolution.route(identifier: "request", opener: opener()), .picker)
    }

    func testWithAppLockOnASuggestionIsLocked() throws {
        let fixture = try XCTUnwrap(fixture)
        let preferences = PreferencesStore(database: fixture.appDatabase)
        var stored = try preferences.read()
        stored.appLock = true
        try preferences.write(stored)

        let route = try ShareIntentResolution.route(identifier: ShareExtensionFixture.conversationID, opener: opener())

        XCTAssertEqual(route, .locked)
    }

    func testUnreadablePreferencesReadAsLockedAndTheTargetsAreNotRead() {
        var targetReads = 0

        let route = ShareIntentResolution.route(
            identifier: ShareExtensionFixture.conversationID,
            appLock: { throw MsgrStorageError.corruptRecord },
            targets: {
                targetReads += 1
                return [ShareTarget(id: ShareExtensionFixture.conversationID, title: "Mara")]
            }
        )

        XCTAssertEqual(route, .locked)
        XCTAssertEqual(targetReads, 0)
    }

    func testAStoreThatCannotBeOpenedOrReadIsThePicker() {
        let unopenable = ShareStoreOpener(open: { throw MsgrStorageError.databaseMissing })
        XCTAssertEqual(ShareIntentResolution.route(identifier: "mara", opener: unopenable), .picker)

        let unreadable = ShareIntentResolution.route(
            identifier: "mara",
            appLock: { false },
            targets: { throw MsgrStorageError.readFailed }
        )
        XCTAssertEqual(unreadable, .picker)
    }
}

/// Counts store opens from the opener's closure.
private final class OpenCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    func increment() {
        lock.withLock { count += 1 }
    }
}
