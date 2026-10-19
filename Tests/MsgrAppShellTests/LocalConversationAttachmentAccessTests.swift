import Foundation
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrCore
import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-5.5-IOS: the shell's local file access over a real encrypted temp database and attachment store — a view-once
/// photo is consumed by its one open (read into memory, its file DELETED before the row reads consumed), and a second
/// open fails; the voice waveform is computed once from the decoded fixture audio and stored; send failures map to the
/// screen's refusals.
final class LocalConversationAttachmentAccessTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalConversationAttachmentAccessTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Seeded {
        let access: LocalConversationAttachmentAccess
        let store: EncryptedAttachmentStore
        let messages: MessageStore
        let viewOnceID: String
        let voiceID: String
        let photo: AttachmentLocalFile
    }

    private func seeded() throws -> Seeded {
        let root = try XCTUnwrap(directory)
        let database = try MsgrDatabase.open(
            at: root.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let launch = LaunchDatabase { database }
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
        return Seeded(
            access: LocalConversationAttachmentAccess(database: launch, store: store),
            store: store,
            messages: messages,
            viewOnceID: ids.viewOnce,
            voiceID: ids.voice,
            photo: photo
        )
    }

    func testOpeningAViewOncePhotoDeletesItAndMarksItConsumed() async throws {
        let seeded = try seeded()
        let (access, store, messages, photo) = (seeded.access, seeded.store, seeded.messages, seeded.photo)
        let ids = (viewOnce: seeded.viewOnceID, voice: seeded.voiceID)
        let fileURL = try XCTUnwrap(store.url(for: photo.fileID))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        let shown = try await access.openViewOnce(messageID: ids.viewOnce)
        XCTAssertEqual(shown, UITestFixtureMedia.photo())

        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path), "the view-once file is still on disk")
        let record = try messages.attachment(messageID: ids.viewOnce, position: 0)
        XCTAssertEqual(record.state, .consumed)
        XCTAssertNil(record.localFile)
        do {
            _ = try await access.openViewOnce(messageID: ids.viewOnce)
            XCTFail("a consumed view-once photo opened again")
        } catch {}
    }

    /// MSGR-5.9-IOS: the thumbnail / image-viewer read decrypts an ordinary stored photo, but never a view-once one —
    /// that would show it without consuming it — and leaves the view-once file and row untouched.
    func testImageDataReadsAnOrdinaryPhotoButNeverAViewOncePhoto() async throws {
        let seeded = try seeded()
        let ordinary = try seeded.store.storeOutgoing(plaintext: UITestFixtureMedia.photo())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let photoID = try ConversationFixture.seedPhoto(messages: seeded.messages, calendar: calendar, photo: ordinary)

        let shown = try await seeded.access.imageData(messageID: photoID, position: 0)
        XCTAssertEqual(shown, UITestFixtureMedia.photo())

        do {
            _ = try await seeded.access.imageData(messageID: seeded.viewOnceID, position: 0)
            XCTFail("a view-once photo was decrypted without being consumed")
        } catch {}
        let record = try seeded.messages.attachment(messageID: seeded.viewOnceID, position: 0)
        XCTAssertEqual(record.state, .stored, "the refused read changed the view-once row")
        let fileURL = try XCTUnwrap(seeded.store.url(for: seeded.photo.fileID))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testTheVoiceWaveformIsComputedOnceAndStored() async throws {
        let seeded = try seeded()
        let (access, messages) = (seeded.access, seeded.messages)
        let ids = (viewOnce: seeded.viewOnceID, voice: seeded.voiceID)
        XCTAssertNil(try messages.attachment(messageID: ids.voice, position: 0).waveform)

        let bars = try await access.waveform(messageID: ids.voice)

        XCTAssertEqual(bars.count, 24)
        XCTAssertEqual(bars.max(), 255, "the loudest bar is full height")
        XCTAssertGreaterThan(Set(bars).count, 3, "the fixture's rising and falling tone has a shape")
        XCTAssertEqual(try messages.attachment(messageID: ids.voice, position: 0).waveform, bars, "not stored")
        let temps = try FileManager.default.contentsOfDirectory(
            atPath: XCTUnwrap(directory).appendingPathComponent("attachments/tmp").path
        )
        XCTAssertEqual(temps, [], "the decrypted temp file was left behind")
    }

    func testAStoredPhotoDecryptsAndATempFileIsDeletedOnClose() async throws {
        let seeded = try seeded()
        let (access, messages) = (seeded.access, seeded.messages)
        let conversation = try messages.snapshot(conversationID: ConversationFixture.conversationID)
        let voice = try XCTUnwrap(conversation.messages
            .first { !$0.attachments.isEmpty && !$0.attachments[0].viewOnce })
        let url = try await access.openTempFile(messageID: voice.id, position: 0)
        XCTAssertEqual(url.pathExtension, "m4a")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        await access.closeTempFile(url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testSendFailuresMapToTheScreensRefusals() {
        XCTAssertEqual(LiveConversationMessaging.refusal(.attachmentTooLarge), .tooLarge)
        XCTAssertEqual(LiveConversationMessaging.refusal(.rateLimited(retryAfter: 60)), .rateLimited(retryAfter: 60))
        XCTAssertEqual(LiveConversationMessaging.refusal(.network), .failed)
        XCTAssertEqual(LiveConversationMessaging.refusal(.attachmentUploadFailed), .failed)
        let draft = AttachmentDraft(
            content: .data(Data([1])),
            contentType: "audio/mp4",
            fileName: nil,
            byteCount: 1,
            durationMs: 42000
        )
        let source = LiveConversationMessaging.source(draft)
        XCTAssertEqual(source.durationMs, 42000)
        XCTAssertEqual(source.content, .data(Data([1])))
        XCTAssertFalse(source.viewOnce)
    }
}
