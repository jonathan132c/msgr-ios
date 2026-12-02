import Foundation
@testable import MsgrShareExtension
import MsgrStorage
import XCTest

/// MSGR-28.4-IOS: the share sheet's conversation picker over a real encrypted store in a throwaway App Group container,
/// opened through the extension's production environment.
@MainActor
final class SharePickerModelTests: XCTestCase {
    private var fixture: ShareExtensionFixture?

    override func setUp() async throws {
        fixture = try ShareExtensionFixture()
    }

    override func tearDown() async throws {
        fixture?.remove()
    }

    func testItListsTheChatListsConversationsWithoutBlockedOnesOrRequests() async throws {
        let fixture = try XCTUnwrap(fixture)
        let conversations = ConversationStore(database: fixture.appDatabase)
        try conversations.insertConversation(NewConversation(id: "group", kind: .group, title: "  Tenants Union "))
        try conversations.insertConversation(NewConversation(
            id: "untitled", kind: .direct, title: nil, recipientAci: "2b6f1f0a-5f43-4a43-9d7e-0f1d2c3b4a59"
        ))
        try conversations.insertConversation(NewConversation(
            id: "blocked", kind: .direct, title: "Blocked", recipientAci: "3b6f1f0a-5f43-4a43-9d7e-0f1d2c3b4a59"
        ))
        try conversations.setBlocked(true, conversationID: "blocked")
        try conversations.insertConversation(NewConversation(
            id: "request", kind: .direct, title: "Stranger", recipientAci: "4b6f1f0a-5f43-4a43-9d7e-0f1d2c3b4a59",
            isMessageRequest: true
        ))
        let parts = fixture.parts
        let model = SharePickerModel(conversations: { parts.conversations })

        await model.load()

        guard case let .ready(rows) = model.state else { return XCTFail("not ready: \(model.state)") }
        XCTAssertEqual(Set(rows.map(\.id)), ["mara", "group", "untitled"])
        XCTAssertEqual(rows.first { $0.id == "group" }?.name, "Tenants Union")
        XCTAssertEqual(rows.first { $0.id == "untitled" }?.name, "Unknown")
        XCTAssertEqual(rows.first { $0.id == "mara" }?.name, "Mara")
        // The chat list's own order, unchanged.
        let listed = try conversations.snapshot(ChatListQuery()).entries.map(\.id).filter { $0 != "blocked" }
        XCTAssertEqual(rows.map(\.id), listed)
    }

    func testAStoreThatCannotBeOpenedIsUnavailableNotEmpty() async {
        let model = SharePickerModel(conversations: nil)

        await model.load()

        XCTAssertEqual(model.state, .unavailable)
    }

    func testChoosingAnswersOnceWithAListedConversation() async throws {
        let parts = try XCTUnwrap(fixture).parts
        let model = SharePickerModel(conversations: { parts.conversations })
        var chosen: [String] = []
        model.onChoose = { chosen.append($0) }
        await model.load()

        model.choose("not-listed")
        model.choose("mara")
        model.choose("mara")
        model.cancel()

        XCTAssertEqual(chosen, ["mara"])
        XCTAssertEqual(model.state, .sending)
    }

    func testCancelAnswersOnceAndBlocksALaterChoice() async throws {
        let parts = try XCTUnwrap(fixture).parts
        let model = SharePickerModel(conversations: { parts.conversations })
        var cancels = 0
        var chosen: [String] = []
        model.onCancel = { cancels += 1 }
        model.onChoose = { chosen.append($0) }
        await model.load()

        model.cancel()
        model.cancel()
        model.choose("mara")

        XCTAssertEqual(cancels, 1)
        XCTAssertEqual(chosen, [])
    }

    func testAFailedShareIsShownAndAnsweredOnlyWhenDismissed() async throws {
        let parts = try XCTUnwrap(fixture).parts
        let model = SharePickerModel(conversations: { parts.conversations })
        var dismissals = 0
        var cancels = 0
        model.onDismiss = { dismissals += 1 }
        model.onCancel = { cancels += 1 }
        await model.load()
        model.choose("mara")

        model.shareFailed(.tooLarge)

        XCTAssertEqual(model.state, .failed("This photo is too large to share."))
        XCTAssertEqual(dismissals, 0)
        model.cancel()
        model.dismissFailure()
        model.dismissFailure()
        XCTAssertEqual(dismissals, 1)
        XCTAssertEqual(cancels, 0)
    }

    func testEveryShareFailureHasItsOwnText() {
        XCTAssertEqual(
            SharePickerModel.failureText(for: .conversationNotFound), "That chat is no longer available."
        )
        XCTAssertEqual(SharePickerModel.failureText(for: .nothingToShare), "msgr can't share this item.")
        XCTAssertEqual(SharePickerModel.failureText(for: .failed), "Couldn't add this to the chat. Try again.")
    }

    func testDismissingWithoutAFailureDoesNothing() async throws {
        let parts = try XCTUnwrap(fixture).parts
        let model = SharePickerModel(conversations: { parts.conversations })
        var dismissals = 0
        model.onDismiss = { dismissals += 1 }
        await model.load()

        model.dismissFailure()

        XCTAssertEqual(dismissals, 0)
    }

    func testTheStoreIsOpenedOnceOffTheMainThreadByTheLoad() async throws {
        let parts = try XCTUnwrap(fixture).parts
        let opens = OpenLog()
        let opener = ShareStoreOpener(open: {
            opens.record(onMain: Thread.isMainThread)
            return parts
        })
        let model = SharePickerModel(conversations: { try opener.parts().conversations })
        XCTAssertNil(opener.opened)

        await model.load()

        XCTAssertEqual(opens.mainFlags, [false])
        XCTAssertNotNil(opener.opened)
        _ = try opener.parts()
        XCTAssertEqual(opens.mainFlags.count, 1)
        guard case let .ready(rows) = model.state else { return XCTFail("not ready: \(model.state)") }
        XCTAssertEqual(rows.map(\.id), ["mara"])
    }

    func testAFailedOpenIsUnavailableAndNotRetried() async {
        let opens = OpenLog()
        let opener = ShareStoreOpener(open: {
            opens.record(onMain: Thread.isMainThread)
            throw MsgrStorageError.databaseMissing
        })
        let model = SharePickerModel(conversations: { try opener.parts().conversations })

        await model.load()

        XCTAssertEqual(model.state, .unavailable)
        XCTAssertNil(opener.opened)
        XCTAssertThrowsError(try opener.parts())
        XCTAssertEqual(opens.mainFlags, [false])
    }
}

/// Records each store open and whether it ran on the main thread.
private final class OpenLog: @unchecked Sendable {
    private let lock = NSLock()
    private var flags: [Bool] = []

    func record(onMain: Bool) {
        lock.withLock { flags.append(onMain) }
    }

    var mainFlags: [Bool] {
        lock.withLock { flags }
    }
}
