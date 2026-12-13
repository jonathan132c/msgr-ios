import Foundation
@testable import MsgrChatsFeature
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-33.17-IOS AC5, the chat list: the screenshot-requirement system row is the conversation's newest message, so
/// the row previews its text verbatim — like the disappearing-messages row — over a real encrypted temp database. A
/// locked chat (the requirement applies, Block screenshots off) still reads exactly "Locked: screenshots allowed".
final class ChatRowScreenshotRequirementPreviewTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let groupID = "00000000-0000-4000-8000-0000000000ee"

    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatRowScreenshotRequirementPreviewTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private let presenter = ChatRowPresenter(
        now: Date(timeIntervalSince1970: 1_791_385_200),
        calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_US_POSIX")
    )

    private func entries() throws -> [ChatListEntry] {
        try ConversationStore(database: XCTUnwrap(database)).snapshot(ChatListQuery()).entries
    }

    func testAPeersPolicyRowIsThePreview() throws {
        let database = try XCTUnwrap(database)
        try ConversationStore(database: database).insertConversation(
            NewConversation(id: "mara", kind: .direct, title: "Mara", recipientAci: Self.peer)
        )

        try MessageStore(database: database).applyScreenshotPolicy(
            peerAci: Self.peer, on: true, timestamp: 1_791_385_000_000, guid: "g", receivedAt: 1
        )

        let entry = try XCTUnwrap(entries().first)
        XCTAssertEqual(entry.latestBody, "Mara requires screenshot blocking")
        XCTAssertEqual(ChatRowPresenter.preview(for: entry), "Mara requires screenshot blocking")
        let row = presenter.row(for: entry)
        XCTAssertEqual(ChatRowPresenter.previewLine(for: row, blockScreenshots: true), row.preview)
        XCTAssertEqual(
            ChatRowPresenter.previewLine(for: row, blockScreenshots: false),
            "Locked: screenshots allowed",
            "a locked chat must keep reading the locked line, never the policy row"
        )
    }

    func testTheLocalToggleRowIsThePreview() throws {
        let database = try XCTUnwrap(database)
        try ConversationStore(database: database).insertConversation(
            NewConversation(id: "mara", kind: .direct, title: "Mara", recipientAci: Self.peer)
        )

        try MessageStore(database: database).setOwnScreenshotRequirement(
            conversationID: "mara", on: true, timestamp: 1_791_385_000_000
        )

        XCTAssertEqual(try entries().first?.latestBody, "You required screenshot blocking")
    }

    func testAGroupsRowIsThePreview() throws {
        let database = try XCTUnwrap(database)
        let groups = GroupStore(database: database)
        try groups.save(GroupRecord(id: Self.groupID, key: nil, revision: 1, name: "Tenants"))

        try groups.saveRefreshed(
            GroupRecord(id: Self.groupID, key: nil, revision: 2, name: "Tenants", blockScreenshotters: true),
            ownAci: Self.peer,
            rowTimestamp: 1_791_385_000_000
        )

        let entry = try XCTUnwrap(entries().first)
        XCTAssertEqual(ChatRowPresenter.preview(for: entry), "Screenshot blocking is now required in this group")
    }
}
