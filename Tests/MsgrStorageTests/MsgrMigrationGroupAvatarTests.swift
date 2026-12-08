import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-6.16-IOS: `v32_group_avatar` adds the group photo's columns after every shipped migration, and `GroupStore`'s
/// avatar writers are the only ones that touch them — a re-save (rename, roster, permissions) keeps the photo.
final class MsgrMigrationGroupAvatarTests: XCTestCase {
    private var directory: URL?
    private let groupID = "4f0d2a6c-8b3e-4c71-a95d-6e1f2b3c4d5a"
    private let photoID = "6a3f0c2e-91b4-4d7a-8e15-2f9c0b7d4e61"

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testItFollowsEveryShippedMigration() {
        XCTAssertEqual(MsgrMigrations.identifiers.last, "v32_group_avatar")
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(2)),
            ["v31_pending_shares_conversation", "v32_group_avatar"]
        )
    }

    /// Red before the migration exists: `upTo: "v32_group_avatar"` names no migration and the columns are missing.
    func testAnUpgradeKeepsEveryGroupAndAddsEmptyColumns() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v31_pending_shares_conversation")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO conversations (id, kind, title) VALUES ('c', 'group', 'Tenants')")
            try db.execute(
                sql: "INSERT INTO groups (id, conversation_id, revision, avatar_attachment_id) VALUES (?, 'c', 4, ?)",
                arguments: [groupID, photoID]
            )
        }

        try MsgrMigrations.migrator.migrate(queue, upTo: "v32_group_avatar")

        try queue.read { db in
            let row = try XCTUnwrap(Row.fetchOne(
                db,
                sql: "SELECT revision, avatar_attachment_id, avatar, avatar_loaded_id FROM groups WHERE id = ?",
                arguments: [groupID]
            ))
            XCTAssertEqual(row["revision"] as Int, 4)
            XCTAssertEqual(row["avatar_attachment_id"] as String?, photoID)
            XCTAssertNil(row["avatar"] as Data?)
            XCTAssertNil(row["avatar_loaded_id"] as String?)
        }
    }

    func testThePhotoRoundTripsSurvivesAResaveAndClears() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }
        let groups = GroupStore(database: database)
        var record = GroupRecord(id: groupID, key: Data(repeating: 1, count: 32), revision: 1, name: "Tenants")
        record.avatarAttachmentId = photoID
        let conversation = try groups.save(record)
        XCTAssertNil(try groups.avatar(groupID: groupID))

        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        try groups.setAvatar(groupID: groupID, jpeg: jpeg, attachmentId: photoID)
        XCTAssertEqual(try groups.avatar(groupID: groupID), GroupAvatar(jpeg: jpeg, attachmentId: photoID))
        XCTAssertEqual(try groups.avatar(conversationID: conversation), jpeg)

        record.name = "Tenants Union"
        try groups.save(record)
        XCTAssertEqual(try groups.avatar(groupID: groupID)?.jpeg, jpeg, "a re-save (rename) dropped the photo")

        try groups.clearAvatar(groupID: groupID)
        XCTAssertNil(try groups.avatar(groupID: groupID))
        XCTAssertNil(try groups.avatar(conversationID: conversation))
        XCTAssertThrowsError(try groups.setAvatar(groupID: UUID().uuidString, jpeg: jpeg, attachmentId: photoID))
    }
}
