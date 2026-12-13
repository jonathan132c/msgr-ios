import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-6.16-IOS: `v32_group_avatar` adds the group photo after every shipped migration — its token on `groups`, its
/// bytes in their own `group_avatars` table — and `GroupStore`'s avatar writers are the only ones that touch them: a
/// re-save (rename, roster, permissions) keeps the photo, and no group read or `UPDATE groups` carries the BLOB.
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
        // MSGR-33.15-IOS's v33_group_wipe follows it, then MSGR-33.10-IOS's v36_screenshot_policy, then
        // MSGR-33.7-IOS's v34_peer_screenshot_flag last.
        XCTAssertEqual(MsgrMigrations.identifiers.last, "v34_peer_screenshot_flag")
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(7)),
            [
                "v31_pending_shares_conversation",
                "v32_group_avatar",
                "v33_group_wipe",
                "v34_own_story_videos",
                "v35_direct_disbands",
                "v36_screenshot_policy",
                "v34_peer_screenshot_flag",
            ]
        )
    }

    /// Red before the migration exists: `upTo: "v32_group_avatar"` names no migration and the columns are missing.
    func testAnUpgradeKeepsEveryGroupAndAddsAnEmptyPhotoTable() throws {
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
                sql: "SELECT revision, avatar_attachment_id, avatar_loaded_id FROM groups WHERE id = ?",
                arguments: [groupID]
            ))
            XCTAssertEqual(row["revision"] as Int, 4)
            XCTAssertEqual(row["avatar_attachment_id"] as String?, photoID)
            XCTAssertNil(row["avatar_loaded_id"] as String?)
            XCTAssertEqual(try db.columns(in: "group_avatars").map(\.name), ["group_id", "avatar"])
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM group_avatars"), 0)
            XCTAssertFalse(
                try db.columns(in: "groups").contains { $0.name == "avatar" },
                "the photo BLOB is in the hot groups row"
            )
        }
    }

    /// The review thread on v32: the photo (up to 32 MiB) stays out of the `groups` row, so `group(id:)` — every
    /// refresh before a group send — never selects it, and a save or key rotation never rewrites it.
    func testTheGroupRowNeverCarriesThePhoto() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)), keychain: InMemoryKeychain()
        )
        defer { try? database.close() }
        let groups = GroupStore(database: database)
        var record = GroupRecord(id: groupID, key: Data(repeating: 1, count: 32), revision: 1, name: "Tenants")
        record.avatarAttachmentId = photoID
        try groups.save(record)
        let jpeg = Data(repeating: 0xAB, count: 64 * 1024)
        try groups.setAvatar(groupID: groupID, jpeg: jpeg, attachmentId: photoID)

        try database.queue.read { db in
            let row = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT * FROM groups WHERE id = ?", arguments: [groupID]))
            XCTAssertFalse(row.databaseValues.contains(jpeg.databaseValue), "groups.* carries the photo")
            XCTAssertEqual(row["avatar_loaded_id"] as String?, photoID)
        }

        record.name = "Tenants Union"
        try groups.save(record)
        try groups.rotateKey(groupID: groupID, key: Data(repeating: 2, count: 32), revision: 2)
        try groups.forgetSenderKeys(groupID: groupID)
        try groups.setSenderKeyDistributed(groupID: groupID, true)
        XCTAssertEqual(try groups.avatar(groupID: groupID), GroupAvatar(jpeg: jpeg, attachmentId: photoID))
        try database.queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM group_avatars"), 1)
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
        try database.queue.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM group_avatars"), 0, "a cleared photo stayed")
        }
        XCTAssertThrowsError(try groups.setAvatar(groupID: UUID().uuidString, jpeg: jpeg, attachmentId: photoID))
    }
}
