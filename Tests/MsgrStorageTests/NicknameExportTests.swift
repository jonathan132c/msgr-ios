import Foundation
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// Private nicknames must leave the store only through nicknameSync, never through a conversation-title exporter.
/// Exercise each production adapter: testing ExportableTitle alone would miss an adapter that reads c.title directly.
final class NicknameExportTests: XCTestCase {
    private static let peer = "0f8c2a4e-6b1d-4f3a-9c7e-2d5b8a1e4f60"
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    override func tearDownWithError() throws {
        database = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func exportedTitles(conversationID: String) throws -> [String?] {
        let database = try XCTUnwrap(database)
        let messages = MessageStore(database: database)
        let inventory = try LinkedStateInventoryStore(database: database).read()
        let history = try messages.historyExport(mediaCutoff: 0)
        let backup = try messages.backupConversations()
        let initial = try XCTUnwrap(inventory.conversations.first { $0.id == conversationID })
        let transferred = try XCTUnwrap(history.conversations.first { $0.id == conversationID })
        let archived = try XCTUnwrap(backup.first { $0.id == conversationID })
        // The backup wire shape represents an unknown title as "", the other adapters use nil.
        return [initial.title, transferred.title, archived.title.isEmpty ? nil : archived.title]
    }

    func testEveryExporterUsesTheSharedNameInsteadOfTheNickname() throws {
        let database = try XCTUnwrap(database)
        let conversations = ConversationStore(database: database)
        let id = try conversations.openOrCreateDirectConversation(aci: Self.peer)
        let peers = PeerProfileStore(database: database)
        let key = Data(repeating: 0x21, count: PeerProfileStore.keyLength)
        try peers.learnProfileKey(aci: Self.peer, key: key)
        try peers.recordFetch(
            aci: Self.peer,
            key: key,
            profile: FetchedProfile(name: ProfileName("Mara Okafor"), about: nil, avatar: nil),
            now: 1
        )
        try peers.setNickname(conversationID: id, nickname: XCTUnwrap(ContactNickname("Mars")), now: 1000)

        XCTAssertEqual(try MessageStore(database: database).snapshot(conversationID: id).title, "Mars")
        XCTAssertEqual(try exportedTitles(conversationID: id), [String?](repeating: "Mara Okafor", count: 3))

        try peers.setNickname(conversationID: id, nickname: nil, now: 2000)
        XCTAssertEqual(try exportedTitles(conversationID: id), [String?](repeating: "Mara Okafor", count: 3))
    }

    func testANicknameOnlyContactExportsNoTitleEvenAfterRemoval() throws {
        let database = try XCTUnwrap(database)
        let id = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.peer)
        let peers = PeerProfileStore(database: database)
        try peers.setNickname(conversationID: id, nickname: XCTUnwrap(ContactNickname("Mars")), now: 1000)

        XCTAssertEqual(try MessageStore(database: database).snapshot(conversationID: id).title, "Mars")
        XCTAssertEqual(try exportedTitles(conversationID: id), [nil, nil, nil])

        try peers.setNickname(conversationID: id, nickname: nil, now: 2000)
        XCTAssertNil(try MessageStore(database: database).snapshot(conversationID: id).title)
        XCTAssertEqual(try exportedTitles(conversationID: id), [nil, nil, nil])
    }

    func testTheNicknameDoesNotEnterTheExportedGroupRoster() throws {
        let database = try XCTUnwrap(database)
        let groups = GroupStore(database: database)
        let groupID = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
        try groups.save(GroupRecord(
            id: groupID,
            key: Data(repeating: 0x01, count: 32),
            revision: 1,
            name: "Tenants",
            members: [GroupMember(aci: Self.peer, role: .member, displayName: "Mara Okafor")]
        ))
        try PeerProfileStore(database: database).setNickname(
            aci: Self.peer, nickname: XCTUnwrap(ContactNickname("Mars")), now: 1000
        )

        XCTAssertEqual(try groups.memberName(groupID: groupID, aci: Self.peer), "Mars")
        let inventory = try LinkedStateInventoryStore(database: database).read()
        let group = try XCTUnwrap(inventory.groups.first { $0.id == groupID })
        XCTAssertEqual(group.members.map(\.displayName), ["Mara Okafor"])
    }
}
