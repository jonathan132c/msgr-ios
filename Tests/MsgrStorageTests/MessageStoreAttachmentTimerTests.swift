import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-5.5-IOS x MSGR-5.3-IOS: an attachment message in a chat with a disappearing-message timer follows the text
/// rules — an outgoing one expires `timer` after it was sent, an incoming one carries the sender's timer and starts
/// its countdown when read — and its stored file is removed with the row.
final class MessageStoreAttachmentTimerTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"
    /// T: 2027-01-15 08:00:00 UTC in ms.
    private static let start: Int64 = 1_800_000_000_000
    private static let fileID = "7c2e3f40-5162-4374-a859-6a7b8c9daebf"

    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: MessageStore?
    private var conversations: ConversationStore?
    private let files = RecordingAttachmentFiles()

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        store = MessageStore(database: database, attachmentFiles: files)
        conversations = ConversationStore(database: database)
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func requireStore() throws -> MessageStore {
        try XCTUnwrap(store)
    }

    private func peerConversation(timer: Int) throws -> String {
        let conversation = try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: Self.peer)
        try XCTUnwrap(database).queue.write { db in
            try db.execute(
                sql: "UPDATE conversations SET timer_seconds = ? WHERE id = ?",
                arguments: [timer, conversation]
            )
        }
        return conversation
    }

    private func column<T: DatabaseValueConvertible>(_ name: String, of id: String) throws -> T? {
        try XCTUnwrap(database).queue.read { db in
            try T.fetchOne(db, sql: "SELECT \(name) FROM messages WHERE id = ?", arguments: [id])
        }
    }

    private static func storedPhoto() -> NewAttachment {
        NewAttachment(
            remoteID: "0F8E2A64-5B3C-4D1E-9A7F-2C6B8D4E1A35",
            contentType: "image/jpeg",
            size: 5,
            digest: Data(repeating: 0x22, count: 32),
            localFile: AttachmentLocalFile(
                fileID: fileID,
                key: Data(repeating: 0x44, count: 32),
                nonce: Data(repeating: 0x55, count: 12)
            ),
            state: .stored
        )
    }

    func testAnOutgoingAttachmentInATimedChatExpiresAndItsFileIsRemoved() throws {
        let store = try requireStore()
        let conversation = try peerConversation(timer: 30)
        let file = try XCTUnwrap(directory).appendingPathComponent("photo.bin")
        try Data("photo".utf8).write(to: file)
        files.store(file, as: Self.fileID)

        let id = try store.insertOutgoingAttachment(
            conversationID: conversation,
            body: nil,
            attachments: [Self.storedPhoto()],
            timestamp: Self.start
        )

        XCTAssertEqual(try column("expire_timer_seconds", of: id) as Int?, 30, "the chat's timer is on the row")
        XCTAssertEqual(try column("expires_at", of: id) as Int64?, Self.start + 30000, "T + 30 s, counted from send")
        XCTAssertEqual(try store.nextExpiry(), MessageStore.date(Self.start + 30000))

        let deleted = try store.deleteExpired(now: MessageStore.date(Self.start + 30000))

        XCTAssertEqual(deleted, [id])
        XCTAssertEqual(files.removedFileIDs, [[Self.fileID]], "the stored file is handed to the remover")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "the attachment file is gone")
    }

    func testAnUnreadVideoExpiresFromSendAndIsExcludedFromBackups() throws {
        let store = try requireStore()
        let receivedAt = Self.start + 3000
        let deadline = Self.start + 86_400_000
        var video = Self.storedPhoto()
        video.contentType = "video/quicktime"
        video.expireAfterSendSeconds = 86400
        let content = IncomingContent.attachment(
            timestamp: Self.start, body: nil, attachments: [video], expireTimerSeconds: 86400
        )
        guard case let .storedAttachment(id, conversationID) = try store.apply(
            content, guid: UUID().uuidString, sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: receivedAt
        ) else { return XCTFail("video not stored") }

        XCTAssertEqual(try column("expires_at", of: id) as Int64?, deadline)
        XCTAssertEqual(try column("exclude_from_backup", of: id) as Int?, 1)
        try store.markRead(conversationID: conversationID, messageIDs: [id], readAt: receivedAt)
        XCTAssertEqual(try column("expires_at", of: id) as Int64?, deadline)
        XCTAssertEqual(try store.deleteExpired(now: MessageStore.date(deadline)), [id])

        let guid = UUID().uuidString
        let expired = try store.apply(
            content, guid: guid, sourceAci: Self.peer, sourceDeviceId: 1, receivedAt: deadline
        )
        XCTAssertEqual(expired, .ignored)
        XCTAssertTrue(try store.isProcessed(guid: guid))
    }

    func testAnIncomingTimedAttachmentHasNoExpiryUntilReadThenCountsDown() throws {
        let store = try requireStore()
        var photo = Self.storedPhoto()
        photo.localFile = nil
        photo.state = .pending
        photo.transportKey = Data(repeating: 0x11, count: 32)
        photo.transportNonce = Data(repeating: 0x33, count: 12)
        guard case let .storedAttachment(id, conversation) = try store.apply(
            .attachment(timestamp: Self.start, body: nil, attachments: [photo], expireTimerSeconds: 30),
            guid: UUID().uuidString,
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: Self.start
        ) else { return XCTFail("not stored") }

        XCTAssertEqual(try column("expire_timer_seconds", of: id) as Int?, 30, "the sender's timer is kept")
        XCTAssertNil(try column("expires_at", of: id) as Int64?, "NULL before the read")

        try store.markRead(conversationID: conversation, messageIDs: [id], readAt: Self.start + 100_000)

        XCTAssertEqual(try column("expires_at", of: id) as Int64?, Self.start + 130_000, "read at T + 100 s, +30 s")
    }
}
