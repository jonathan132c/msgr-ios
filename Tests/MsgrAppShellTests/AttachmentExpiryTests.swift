import Foundation
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrCore
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-5.5-IOS x MSGR-5.3-IOS: an expired disappearing message's attachment file is removed from the encrypted store
/// with its row — at the launch purge and by the expiry job's sweep — over a real encrypted temp database and store.
@MainActor
final class AttachmentExpiryTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AttachmentExpiryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
    }

    override func tearDown() async throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Seeded {
        let database: MsgrDatabase
        let store: EncryptedAttachmentStore
        let voiceID: String
        let voiceFile: URL
        let photoFile: URL
    }

    /// The conversation artboard with its view-once photo and voice message stored, the voice message expired at T.
    private func seeded(expiringAt expiry: Int64) throws -> Seeded {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        self.database = database
        let store = EncryptedAttachmentStore(root: root.appendingPathComponent("attachments", isDirectory: true))
        let messages = MessageStore(database: database)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database),
            messages: messages,
            calendar: calendar
        )
        let photo = try store.storeOutgoing(plaintext: UITestFixtureMedia.photo())
        let voice = try store.storeOutgoing(plaintext: UITestFixtureMedia.voice())
        let ids = try ConversationFixture.seedAttachments(
            messages: messages,
            calendar: calendar,
            viewOncePhoto: photo,
            voice: voice
        )
        try database.queue.write { db in
            try db.execute(sql: "UPDATE messages SET expires_at = ? WHERE id = ?", arguments: [expiry, ids.voice])
        }
        return try Seeded(
            database: database,
            store: store,
            voiceID: ids.voice,
            voiceFile: XCTUnwrap(store.url(for: voice.fileID)),
            photoFile: XCTUnwrap(store.url(for: photo.fileID))
        )
    }

    func testTheLaunchPurgeRemovesAnExpiredMessagesAttachmentFile() throws {
        let seeded = try seeded(expiringAt: 1000)
        XCTAssertTrue(FileManager.default.fileExists(atPath: seeded.voiceFile.path))

        ExpiryJob.purge(
            seeded.database,
            attachmentFiles: EncryptedAttachmentFileRemover(store: seeded.store),
            now: Date(timeIntervalSince1970: 2)
        )

        XCTAssertNil(try MessageStore(database: seeded.database).attachments(messageID: seeded.voiceID).first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: seeded.voiceFile.path), "the expired file is on disk")
        XCTAssertTrue(FileManager.default.fileExists(atPath: seeded.photoFile.path), "a live file was removed")
    }

    func testTheExpiryJobsSweepRemovesAnExpiredMessagesAttachmentFile() async throws {
        let seeded = try seeded(expiringAt: 1000)
        let database = seeded.database
        let files = EncryptedAttachmentFileRemover(store: seeded.store)
        let job = ExpiryJob(
            makeStore: { MessageStore(database: database, attachmentFiles: files) },
            now: { Date(timeIntervalSince1970: 2) },
            timers: ManualExpiryTimers()
        )

        await job.sweep().value

        XCTAssertNil(try MessageStore(database: database).attachments(messageID: seeded.voiceID).first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: seeded.voiceFile.path), "the expired file is on disk")
        XCTAssertTrue(FileManager.default.fileExists(atPath: seeded.photoFile.path), "a live file was removed")
    }

    /// MSGR-5.15-IOS AC4: a GIF sent into the 1-week disappearing chat is sealed at rest (no plaintext GIF magic on
    /// disk), carries the production expiry (`insertOutgoingAttachment` → `ExpiryRule`, not a hand-set column) and,
    /// once its TIMER passed, the expiry job's sweep removes its row AND its ciphertext exactly as for any other type —
    /// while the unexpired photo's file stays. Pinning test: the deletion path never switched on content type.
    func testTheExpiryJobsSweepRemovesAnExpiredGIFsCiphertext() async throws {
        let seeded = try seeded(expiringAt: Int64.max)
        let gifBytes = try Data(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Fixtures/animated.gif")
        )
        let sealed = try seeded.store.storeOutgoing(plaintext: gifBytes)
        let gifFile = try XCTUnwrap(seeded.store.url(for: sealed.fileID))
        let sentAt: Int64 = 1_000_000
        let gifID = try MessageStore(database: seeded.database).insertOutgoingAttachment(
            conversationID: ConversationFixture.conversationID,
            body: nil,
            attachments: [
                NewAttachment(
                    remoteID: UUID().uuidString.lowercased(),
                    contentType: "image/gif",
                    fileName: "party.gif",
                    size: Int64(gifBytes.count),
                    width: 1,
                    height: 1,
                    digest: Data(count: 32),
                    localFile: sealed,
                    state: .stored
                ),
            ],
            timestamp: sentAt
        )
        let onDisk = try Data(contentsOf: gifFile)
        XCTAssertNil(onDisk.range(of: Data("GIF8".utf8)), "the GIF is not encrypted at rest")
        XCTAssertEqual(try seeded.store.read(sealed), gifBytes)
        let expiresAt = sentAt + Int64(ConversationFixture.timerSeconds) * 1000
        let database = seeded.database
        let files = EncryptedAttachmentFileRemover(store: seeded.store)
        let job = ExpiryJob(
            makeStore: { MessageStore(database: database, attachmentFiles: files) },
            now: { Date(timeIntervalSince1970: TimeInterval(expiresAt + 1000) / 1000) },
            timers: ManualExpiryTimers()
        )

        await job.sweep().value

        XCTAssertNil(try MessageStore(database: database).attachments(messageID: gifID).first, "the GIF row survived")
        XCTAssertFalse(FileManager.default.fileExists(atPath: gifFile.path), "the expired GIF's ciphertext is on disk")
        XCTAssertTrue(FileManager.default.fileExists(atPath: seeded.photoFile.path), "a live file was removed")
    }

    /// MSGR-11.25-IOS: a file whose post-commit removal failed (no row names it any more) is retried by the orphan
    /// sweep; files rows still name, an unreferenced file younger than the grace (a write about to commit its row),
    /// and the outbox are kept.
    func testTheOrphanSweepRemovesOnlyOldUnreferencedFiles() throws {
        let seeded = try seeded(expiringAt: 1000)
        let now = Date()
        let old = now.addingTimeInterval(-2 * EncryptedAttachmentFileRemover.orphanGrace)
        let orphan = try seeded.store.storeOutgoing(plaintext: Data("left behind".utf8))
        let fresh = try seeded.store.storeOutgoing(plaintext: Data("row not committed yet".utf8))
        let orphanFile = try XCTUnwrap(seeded.store.url(for: orphan.fileID))
        let freshFile = try XCTUnwrap(seeded.store.url(for: fresh.fileID))
        try FileManager.default.createDirectory(at: seeded.store.outbox, withIntermediateDirectories: true)
        let outboxFile = seeded.store.outbox.appendingPathComponent(UUID().uuidString.lowercased())
        try Data("uploading".utf8).write(to: outboxFile)
        for file in [orphanFile, seeded.voiceFile, seeded.photoFile, outboxFile] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        }

        let removed = EncryptedAttachmentFileRemover(store: seeded.store).removeOrphans(in: seeded.database, now: now)

        XCTAssertEqual(removed, [orphan.fileID])
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanFile.path), "the orphan is still on disk")
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshFile.path), "a file inside the grace was removed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: seeded.voiceFile.path), "a referenced file was removed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: seeded.photoFile.path), "a referenced file was removed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outboxFile.path), "the outbox was swept")
    }
}
