import Foundation
import GRDB
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

private let linkPreviewMigrationOrder = [
    "v14_link_previews",
    "v13_call_history",
    "v15_folder_index",
    "v16_profile_versions",
]
    + ["v16_account_state", "v16_contact_names", "v17_onboarding", "v18_extension_notified", "v19_muted"]
    + ["v19_backup_last_success", "v20_nicknames", "v21_in_app_sounds", "v21_backup_paid_media"]
    + ["v21_stories", "v22_story_replies", "v23_story_lists", "v21_notification_lookup", "v24_own_stories"]
    + ["v25_reaction_notifications", "v26_chat_background"]
    + ["v27_chat_background_revision", "v28_chat_background_index", "v29_chat_background_photos"]
    + ["v30_pending_shares", "v31_pending_shares_conversation", "v32_group_avatar", "v33_group_wipe"]
    + ["v34_own_story_videos", "v35_direct_disbands", "v36_screenshot_policy", "v34_peer_screenshot_flag"]

/// MSGR-5.13-IOS: `v14_link_previews` and `MessageStore+LinkPreviews` — a card commits with its text, survives a
/// restart (close + reopen of the encrypted file), never shows its thumbnail as an attachment bubble, a notification or
/// a chat-list photo, and goes with its message through the existing attachment lifecycle (expiry removes the card, the
/// thumbnail row AND hands its sealed file to `AttachmentFileRemoving`).
final class LinkPreviewStorageTests: XCTestCase {
    private var directory: URL?
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    private static let url = "https://news.example/a?b=1"
    private static let body = "Read this: \(url)"

    override func setUpWithError() throws {
        directory = try Fixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func pendingThumbnail() -> NewAttachment {
        NewAttachment(
            remoteID: "0f1e2d3c-4b5a-4968-8778-695a4b3c2d1e",
            contentType: "image/jpeg",
            size: 2048,
            width: 64,
            height: 48,
            digest: Data(repeating: 1, count: 32),
            transportKey: Data(repeating: 2, count: 32),
            transportNonce: Data(repeating: 3, count: 12),
            state: .pending
        )
    }

    private static func incoming(timer: Int? = nil) -> IncomingContent {
        .text(
            timestamp: 1000,
            body: body,
            quote: nil,
            expireTimerSeconds: timer,
            linkPreview: NewLinkPreview(
                url: url,
                title: "Headline",
                description: "Summary",
                thumbnail: pendingThumbnail()
            )
        )
    }

    func testTheMigrationAddsTheTableTheRoleAndTheSwitch() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v12_message_previews")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO conversations (id, kind) VALUES ('c1', 'direct')")
            try db.execute(sql: """
            INSERT INTO messages (id, conversation_id, timestamp, body, kind) VALUES ('m1', 'c1', 1, 'x', 'text')
            """)
            try db.execute(sql: """
            INSERT INTO attachments (message_id, position, content_type, size, view_once, digest, state)
            VALUES ('m1', 0, 'image/jpeg', 1, 0, zeroblob(32), 'pending')
            """)
        }

        try MsgrMigrations.migrator.migrate(queue)

        try queue.read { db in
            XCTAssertEqual(
                try db.columns(in: "link_previews").map(\.name),
                ["message_id", "url", "title", "description", "thumbnail_position"]
            )
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT role FROM attachments"), "file", "old rows are files")
            XCTAssertEqual(try Bool.fetchOne(db, sql: "SELECT link_previews FROM preferences"), true)
        }
        // It followed every migration shipped before it; MSGR-8.8-IOS's v13_call_history, then MSGR-11.50-IOS's
        // v15_folder_index, MSGR-2.15-IOS's v16_profile_versions, MSGR-7.5-IOS's v16_account_state and
        // MSGR-2.12-IOS's v16_contact_names, then MSGR-4.19-IOS's v17_onboarding, then MSGR-4.21-IOS's
        // v18_extension_notified, then MSGR-18.2-IOS's v19_muted, then MSGR-9.4-IOS's v19_backup_last_success, are
        // appended after it.
        XCTAssertEqual(
            Array(MsgrMigrations.identifiers.suffix(linkPreviewMigrationOrder.count)),
            linkPreviewMigrationOrder
        )
    }

    func testV14PreservesAlreadyConfiguredBackups() throws {
        let queue = try DatabaseQueue(path: Fixture.databaseURL(in: XCTUnwrap(directory)).path)
        try MsgrMigrations.migrator.migrate(queue, upTo: "v13_backups")
        try queue.write { db in
            try db.execute(
                sql: "UPDATE preferences SET backup_state = ?, backup_tier_intent = ?, read_receipts = 0 WHERE id = 1",
                arguments: [BackupState.on.rawValue, BackupTier.paid.rawValue]
            )
        }
        try MsgrMigrations.migrator.migrate(queue)
        try queue.read { db in
            let row = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT * FROM preferences WHERE id = 1"))
            XCTAssertEqual(row["backup_state"] as String?, BackupState.on.rawValue)
            XCTAssertEqual(row["backup_tier_intent"] as String?, BackupTier.paid.rawValue)
            XCTAssertEqual(row["read_receipts"] as Bool?, false)
            XCTAssertEqual(row["link_previews"] as Bool?, true)
            XCTAssertTrue(try MsgrMigrations.migrator.appliedIdentifiers(db).contains("v14_link_previews"))
        }
    }

    func testACardCommitsWithItsTextAndSurvivesARestart() throws {
        let root = try XCTUnwrap(directory)
        let keychain = InMemoryKeychain()
        let url = Fixture.databaseURL(in: root)
        var database = try MsgrDatabase.open(at: url, keychain: keychain)
        let outcome = try MessageStore(database: database).apply(
            Self.incoming(),
            guid: "g1",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1000
        )
        guard case let .storedAttachment(messageID, conversationID) = outcome else {
            return XCTFail("a text with a pending thumbnail must be downloaded like an attachment: \(outcome)")
        }
        try database.close()

        database = try MsgrDatabase.open(at: url, keychain: keychain)
        let messages = MessageStore(database: database)
        let row = try XCTUnwrap(messages.snapshot(conversationID: conversationID).messages.first { $0.id == messageID })
        XCTAssertEqual(row.body, Self.body, "the original text is intact")
        XCTAssertEqual(row.attachments, [], "the thumbnail is not an attachment bubble")
        let card = try XCTUnwrap(row.linkPreview)
        XCTAssertEqual(card.url, Self.url)
        XCTAssertEqual(card.title, "Headline")
        XCTAssertEqual(card.description, "Summary")
        XCTAssertEqual(card.thumbnail?.state, .pending)
        XCTAssertEqual(card.thumbnail?.position, MessageStore.linkPreviewThumbnailPosition)

        // The downloader sees the thumbnail like any pending file; storing it shows on the card.
        let pending = try messages.pendingDownloads()
        XCTAssertEqual(pending.map(\.messageID), [messageID])
        let file = AttachmentLocalFile(fileID: "f1", key: Data(count: 32), nonce: Data(count: 12))
        XCTAssertTrue(try messages.markStored(messageID: messageID, position: 0, file: file))
        XCTAssertEqual(try messages.linkPreview(messageID: messageID)?.thumbnail?.state, .stored)

        // A notification still previews the text; the card's thumbnail is not an attachment there either.
        XCTAssertEqual(try messages.notificationPreview(messageID: messageID), Self.body)
        try database.close()
    }

    func testExpiryRemovesTheCardTheThumbnailRowAndItsFile() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)),
            keychain: InMemoryKeychain()
        )
        let remover = RecordingRemover()
        let messages = MessageStore(database: database, attachmentFiles: remover)
        let outcome = try messages.apply(
            Self.incoming(timer: 30),
            guid: "g1",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1000
        )
        guard case let .storedAttachment(messageID, conversationID) = outcome else { return XCTFail("\(outcome)") }
        let file = AttachmentLocalFile(fileID: "thumb-file", key: Data(count: 32), nonce: Data(count: 12))
        XCTAssertTrue(try messages.markStored(messageID: messageID, position: 0, file: file))
        try messages.markRead(conversationID: conversationID, messageIDs: [messageID], readAt: 10000)

        _ = try messages.deleteExpired(now: Date(timeIntervalSince1970: 41))

        XCTAssertEqual(try Fixture.count(database, "SELECT count(*) FROM link_previews", []), 0)
        XCTAssertEqual(try Fixture.count(database, "SELECT count(*) FROM attachments", []), 0)
        XCTAssertEqual(remover.removed, [messageID: ["thumb-file"]], "the sealed thumbnail file was left behind")
        XCTAssertNil(try messages.linkPreview(messageID: messageID))
        try database.close()
    }

    func testAnOutgoingCardIsWrittenInTheInsertingTransaction() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)),
            keychain: InMemoryKeychain()
        )
        let conversation = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.peer)
        let messages = MessageStore(database: database)
        let inserted = try messages.insertOutgoingText(
            conversationID: conversation,
            body: Self.body,
            quote: nil,
            timestamp: 5,
            linkPreview: NewLinkPreview(url: Self.url, title: "Headline", description: nil, thumbnail: nil)
        )
        let card = try XCTUnwrap(messages.linkPreview(messageID: inserted.id))
        XCTAssertEqual(card.url, Self.url)
        XCTAssertNil(card.thumbnail)

        // A refused insert (unknown conversation) writes neither.
        XCTAssertThrowsError(try messages.insertOutgoingText(
            conversationID: "missing",
            body: Self.body,
            quote: nil,
            timestamp: 6,
            linkPreview: NewLinkPreview(url: Self.url, title: nil, description: nil, thumbnail: nil)
        ))
        XCTAssertEqual(try Fixture.count(database, "SELECT count(*) FROM link_previews", []), 1)
        try database.close()
    }

    func testIncomingEditDropsTheOldCardAndItsStoredThumbnail() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)),
            keychain: InMemoryKeychain()
        )
        defer { try? database.close() }
        let remover = RecordingRemover()
        let messages = MessageStore(database: database, attachmentFiles: remover)
        let outcome = try messages.apply(
            Self.incoming(),
            guid: "edit-original",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1000
        )
        guard case let .storedAttachment(id, _) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(try messages.markStored(
            messageID: id,
            position: 0,
            file: AttachmentLocalFile(fileID: "edited-thumb", key: Data(count: 32), nonce: Data(count: 12))
        ))
        let edited = try messages.apply(
            .edit(targetTimestamp: 1000, body: "Link removed", timestamp: 1001),
            guid: "edit-1",
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1001
        )
        XCTAssertEqual(edited, .editApplied(messageID: id))
        XCTAssertNil(try messages.linkPreview(messageID: id))
        XCTAssertEqual(
            try Fixture.count(database, "SELECT count(*) FROM attachments WHERE role = 'linkPreview'", []),
            0
        )
        XCTAssertEqual(remover.removed, [id: ["edited-thumb"]])
    }

    func testOutgoingEditCannotKeepACardForAReplacedURL() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)),
            keychain: InMemoryKeychain()
        )
        defer { try? database.close() }
        let conversation = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.peer)
        let messages = MessageStore(database: database)
        let inserted = try messages.insertOutgoingText(
            conversationID: conversation,
            body: Self.body,
            quote: nil,
            timestamp: 5,
            linkPreview: NewLinkPreview(
                url: Self.url,
                title: "Headline",
                description: nil,
                thumbnail: nil
            )
        )
        try messages.recordOwnEdit(messageID: inserted.id, body: "https://other.example/new", at: 6)
        XCTAssertNil(try messages.linkPreview(messageID: inserted.id))
        XCTAssertEqual(try messages.editHistory(messageID: inserted.id), [Self.body])
    }

    func testTheGenerateLinkPreviewsSwitchRoundTrips() throws {
        let database = try MsgrDatabase.open(
            at: Fixture.databaseURL(in: XCTUnwrap(directory)),
            keychain: InMemoryKeychain()
        )
        let store = PreferencesStore(database: database)
        XCTAssertTrue(try store.read().linkPreviews, "on by default")
        var choice = try store.read()
        choice.linkPreviews = false
        try store.write(choice)
        XCTAssertFalse(try store.read().linkPreviews)
        XCTAssertEqual(try store.read(), choice)
        try database.close()
    }
}

/// Records every `removeAttachmentFiles` call, by message.
private final class RecordingRemover: AttachmentFileRemoving, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String: [String]] = [:]

    var removed: [String: [String]] {
        lock.withLock { calls }
    }

    func removeAttachmentFiles(messageID: String, fileIDs: [String]) {
        lock.withLock { calls[messageID, default: []].append(contentsOf: fileIDs) }
    }
}
