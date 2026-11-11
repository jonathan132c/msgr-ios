import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-4.26-IOS: the conversation screen's unsent text lives on the conversation's own row (`conversations.draft`,
/// the column the chat row previews as "Draft: …"), written only by `MessageStore.setDraft`, so it is read back for
/// that conversation exactly as left and never for another one.
final class MessageStoreDraftTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        let conversations = try ConversationStore(database: XCTUnwrap(database))
        try conversations.insertConversation(NewConversation(id: "a", kind: .direct, title: "Mara"))
        try conversations.insertConversation(NewConversation(id: "b", kind: .direct, title: "Jonas"))
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func store() throws -> MessageStore {
        try MessageStore(database: XCTUnwrap(database))
    }

    func testANewConversationHasNoDraft() throws {
        XCTAssertNil(try store().draft(conversationID: "a"))
    }

    func testADraftRoundTripsExactlyAsTyped() throws {
        let text = "  two  spaces, a line\nbreak and a trailing space "
        try store().setDraft(text, conversationID: "a")
        XCTAssertEqual(try store().draft(conversationID: "a"), text)
    }

    func testADraftIsKeyedToItsOwnConversation() throws {
        let store = try store()
        try store.setDraft("for Mara", conversationID: "a")
        XCTAssertNil(try store.draft(conversationID: "b"), "one chat's draft was read back for another")

        try store.setDraft("for Jonas", conversationID: "b")
        XCTAssertEqual(try store.draft(conversationID: "a"), "for Mara")
        XCTAssertEqual(try store.draft(conversationID: "b"), "for Jonas")
    }

    func testNilOrBlankClearsTheDraft() throws {
        let store = try store()
        try store.setDraft("something", conversationID: "a")
        try store.setDraft(" \n ", conversationID: "a")
        XCTAssertNil(try store.draft(conversationID: "a"))

        try store.setDraft("again", conversationID: "a")
        try store.setDraft(nil, conversationID: "a")
        XCTAssertNil(try store.draft(conversationID: "a"))
    }

    func testTheChatListPreviewsTheStoredDraft() throws {
        try store().setDraft("half a thought", conversationID: "a")
        let entries = try ConversationStore(database: XCTUnwrap(database)).snapshot(ChatListQuery()).entries
        XCTAssertEqual(entries.first { $0.id == "a" }?.draft, "half a thought")
        XCTAssertNil(entries.first { $0.id == "b" }?.draft)
    }

    func testAnUnknownConversationThrowsAndWritesNothing() throws {
        let store = try store()
        XCTAssertThrowsError(try store.setDraft("x", conversationID: "missing")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .conversationNotFound)
        }
        XCTAssertThrowsError(try store.draft(conversationID: "missing")) { error in
            XCTAssertEqual(error as? MsgrStorageError, .conversationNotFound)
        }
    }
}
