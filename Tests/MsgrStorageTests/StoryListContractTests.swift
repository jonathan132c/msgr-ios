import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-23.16-IOS: contracts/msgr-23-16-ios.yaml's `storyLists` stored format against the real code. The record's
/// tables and columns are the v23 schema's, its producer and consumers are the store's real entry points, and rows
/// committed at v23 (Tests/Fixtures/story-lists-v23.json) read back identically through a fresh open — the
/// stored-format compatibility proof. MSGR-23.14-IOS's record, which declares the story send side, is left as it was.
final class StoryListContractTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private typealias Rows = StoryListFixtureRows

    private static func record(_ name: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent("contracts/\(name)"), encoding: .utf8)
    }

    private static func fixture() throws -> Rows {
        let data = try Data(contentsOf: root.appendingPathComponent("Tests/Fixtures/story-lists-v23.json"))
        return try JSONDecoder().decode(Rows.self, from: data)
    }

    func testTheRecordsTablesAreTheRealV23Schema() throws {
        let record = try Self.record("msgr-23-16-ios.yaml")
        for line in [
            "- name: msgr-story-lists-storage-v1", "    migration: v23_story_lists",
            "      story_lists: [id, name, created_at]", "      story_list_members: [list_id, aci]",
            "    producer: StoryListStore.createList", "    fixture: Tests/Fixtures/story-lists-v23.json",
            "- name: content-document-story", "    envelopeType: story",
        ] {
            XCTAssertTrue(record.contains(line + "\n"), "contracts/msgr-23-16-ios.yaml lacks \(line)")
        }
        XCTAssertTrue(MsgrMigrations.identifiers.contains("v23_story_lists"))
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }
        try database.queue.read { db in
            XCTAssertEqual(try db.columns(in: "story_lists").map(\.name), ["id", "name", "created_at"])
            XCTAssertEqual(try db.columns(in: "story_list_members").map(\.name), ["list_id", "aci"])
        }
    }

    /// The send side stays declared by MSGR-23.14-IOS's record: this ticket changes no wire format.
    func testTheStorySendSideIsStillDeclared() throws {
        let record = try Self.record("msgr-23-14-ios.yaml")
        XCTAssertTrue(record.contains("- name: content-document-story\n"))
        XCTAssertTrue(record.contains("    envelopeType: story\n"))
    }

    /// Rows committed at v23 read back identically through a fresh open, by the consumers the record names.
    func testCommittedV23RowsReadBackIdenticallyThroughAFreshOpen() throws {
        let url = try Fixture.databaseURL(in: XCTUnwrap(directory))
        let keychain = InMemoryKeychain()
        let rows = try Self.fixture()
        let first = try MsgrDatabase.open(at: url, keychain: keychain)
        try first.queue.write { db in
            for list in rows.lists {
                try db.execute(
                    sql: "INSERT INTO story_lists (id, name, created_at) VALUES (?, ?, ?)",
                    arguments: [list.id, list.name, list.createdAt]
                )
            }
            for member in rows.members {
                try db.execute(
                    sql: "INSERT INTO story_list_members (list_id, aci) VALUES (?, ?)",
                    arguments: [member.listID, member.aci]
                )
            }
        }
        try first.close()

        let reopened = try MsgrDatabase.open(at: url, keychain: keychain)
        defer { try? reopened.close() }
        XCTAssertEqual(reopened.migrationsAppliedAtOpen, [])
        let store = StoryListStore(database: reopened)
        XCTAssertEqual(try store.lists(), [
            StoryListAudience(id: rows.lists[0].id, name: "Close friends", memberCount: 2),
            StoryListAudience(id: rows.lists[1].id, name: "Family", memberCount: 1),
        ])
        for list in rows.lists {
            XCTAssertEqual(
                try store.members(listID: list.id),
                rows.members.filter { $0.listID == list.id }.map(\.aci).sorted()
            )
        }
    }

    /// The producer writes exactly the fixture's shape: one `story_lists` row and its members, nothing else.
    func testTheProducerWritesTheRecordedShape() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }
        let rows = try Self.fixture()
        let acis = rows.members.filter { $0.listID == rows.lists[0].id }.map(\.aci)
        let createdAt = rows.lists[0].createdAt

        let created = try StoryListStore(database: database, now: { createdAt })
            .createList(name: rows.lists[0].name, acis: acis)

        let written = try database.queue.read { db in
            try Rows(
                lists: Row.fetchAll(db, sql: "SELECT id, name, created_at FROM story_lists").map {
                    StoryListFixtureList(id: $0["id"], name: $0["name"], createdAt: $0["created_at"])
                },
                members: Row.fetchAll(db, sql: "SELECT list_id, aci FROM story_list_members ORDER BY aci").map {
                    StoryListFixtureMember(listID: $0["list_id"], aci: $0["aci"])
                }
            )
        }
        XCTAssertEqual(
            written.lists, [StoryListFixtureList(id: created.id, name: "Close friends", createdAt: 1_767_312_000_000)]
        )
        XCTAssertEqual(written.members, acis.map { StoryListFixtureMember(listID: created.id, aci: $0) })
    }
}

/// Tests/Fixtures/story-lists-v23.json: `story_lists` and `story_list_members` rows as committed at v23.
private struct StoryListFixtureRows: Decodable, Equatable {
    let lists: [StoryListFixtureList]
    let members: [StoryListFixtureMember]
}

private struct StoryListFixtureList: Decodable, Equatable {
    let id: String
    let name: String
    let createdAt: Int64

    enum CodingKeys: String, CodingKey {
        case id, name
        case createdAt = "created_at"
    }
}

private struct StoryListFixtureMember: Decodable, Equatable {
    let listID: String
    let aci: String

    enum CodingKeys: String, CodingKey {
        case listID = "list_id"
        case aci
    }
}
