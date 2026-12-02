import Foundation
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrProtocol
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-28.4-IOS: the app's consumption of the share extension's hand-off (`ShareInbox` over `ShareInboxDrain`) —
/// a shared link lands in the chosen conversation's composer draft, a shared image becomes that screen's pending
/// attachment (in memory), a share leaves the store only once placed, and the orphan sweep never takes a pending
/// image's sealed file.
@MainActor
final class ShareInboxDrainTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: EncryptedAttachmentStore?

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShareInboxDrainTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName), keychain: InMemoryKeychain()
        )
        self.database = database
        store = EncryptedAttachmentStore(
            root: directory.appendingPathComponent("attachments", isDirectory: true), applyProtection: { _, _ in }
        )
        try ConversationStore(database: database).insertConversation(NewConversation(
            id: "chat", kind: .direct, title: "Mara", recipientAci: "8b6f1f0a-5f43-4a43-9d7e-0f1d2c3b4a59", draft: "hi"
        ))
    }

    override func tearDown() async throws {
        database = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func drain() throws -> ShareInboxDrain {
        let database = try XCTUnwrap(database)
        return try ShareInboxDrain(database: { database }, attachmentStore: XCTUnwrap(store))
    }

    private var shares: PendingShareStore {
        get throws { try PendingShareStore(database: XCTUnwrap(database)) }
    }

    func testASharedLinkIsAppendedToTheComposerDraftAndThenRemoved() async throws {
        try shares.insert([.url("https://example.org/a")], conversationID: "chat")
        let inbox = ShareInbox()

        let target = try await inbox.placePending(using: drain())

        XCTAssertEqual(target, "chat")
        let messages = try MessageStore(database: XCTUnwrap(database))
        XCTAssertEqual(try messages.draft(conversationID: "chat"), "hi\nhttps://example.org/a")
        XCTAssertEqual(try shares.pending(), [])
    }

    func testAReplacedShareIsNotDoubled() async throws {
        try shares.insert([.text("same")], conversationID: "chat")
        let inbox = ShareInbox()
        _ = try await inbox.placePending(using: drain())
        // A crash between the draft write and the row delete re-places the same share.
        try shares.insert([.text("same")], conversationID: "chat")

        _ = try await inbox.placePending(using: drain())

        XCTAssertEqual(try MessageStore(database: XCTUnwrap(database)).draft(conversationID: "chat"), "hi\nsame")
    }

    func testASharedImageBecomesTheScreensPendingAttachmentInMemory() async throws {
        let photo = Data((0 ..< 4096).map { UInt8($0 % 251) })
        let file = try XCTUnwrap(store).storeOutgoing(plaintext: photo)
        try shares.insert(
            [.image(file: file, contentType: "image/png", byteCount: Int64(photo.count))], conversationID: "chat"
        )
        let inbox = ShareInbox()

        let target = try await inbox.placePending(using: drain())

        XCTAssertEqual(target, "chat")
        // Not removed until the conversation screen takes it: a kill before then loses nothing.
        XCTAssertEqual(try shares.pending().count, 1)
        let taken = await inbox.takeImage(for: "chat")
        let draft = try XCTUnwrap(taken)
        XCTAssertEqual(draft.content, .data(photo), "the image is handed over in memory, never as a plaintext file")
        XCTAssertEqual(draft.contentType, "image/png")
        XCTAssertEqual(draft.byteCount, Int64(photo.count))
        let again = await inbox.takeImage(for: "chat")
        XCTAssertNil(again)
        await inbox.lastRemoval?.value
        XCTAssertEqual(try shares.pending(), [])
        XCTAssertNil(try XCTUnwrap(store).url(for: file.fileID).flatMap { url in
            FileManager.default.fileExists(atPath: url.path) ? url : nil
        })
    }

    /// MSGR-11.207-IOS (MSGR-28.4-IOS review nit): placing an image holds only its sealed reference; the plaintext is
    /// read when the screen takes it. Red while `placePending` decrypted every pending image into memory up front: the
    /// sealed file deleted after placing was still answered from the cached bytes.
    func testAnImageIsDecryptedOnlyWhenItsScreenTakesIt() async throws {
        let store = try XCTUnwrap(store)
        let file = try store.storeOutgoing(plaintext: Data("photo".utf8))
        try shares.insert([.image(file: file, contentType: "image/png", byteCount: 5)], conversationID: "chat")
        let inbox = ShareInbox()
        let target = try await inbox.placePending(using: drain())
        XCTAssertEqual(target, "chat")

        try store.delete(fileID: file.fileID)
        let taken = await inbox.takeImage(for: "chat")

        XCTAssertNil(taken, "nothing was decrypted before the screen asked for it")
        XCTAssertEqual(try shares.pending().count, 1, "an image the screen could not open stays pending")
    }

    /// MSGR-11.207-IOS: leaving the conversation while its image is still decrypting cancels the take; the share is
    /// neither handed to the gone screen nor removed, and the next opening of that screen takes it. Red while the
    /// removal started regardless of whether the screen was still there.
    func testLeavingTheScreenWhileItsImageDecryptsKeepsTheShare() async throws {
        let photo = Data("photo".utf8)
        let file = try XCTUnwrap(store).storeOutgoing(plaintext: photo)
        try shares.insert([.image(file: file, contentType: "image/png", byteCount: 5)], conversationID: "chat")
        let inbox = ShareInbox()
        _ = try await inbox.placePending(using: drain())

        // The screen's take task, cancelled by its `onDisappear` before the off-main decrypt returns.
        let take = Task { await inbox.takeImage(for: "chat") }
        take.cancel()
        let taken = await take.value

        XCTAssertNil(taken, "nothing is handed to a screen that went away")
        XCTAssertNil(inbox.lastRemoval, "no removal was started")
        XCTAssertEqual(try shares.pending().count, 1, "the share stays pending")
        let reopened = await inbox.takeImage(for: "chat")
        XCTAssertEqual(reopened?.content, .data(photo), "the screen's next opening takes it")
        await inbox.lastRemoval?.value
        XCTAssertEqual(try shares.pending(), [])
    }

    /// MSGR-11.207-IOS: an image whose sealed file exists but does not decrypt never reopens its conversation on the
    /// next activation. Red while placing only checked the file's presence: every pass named "chat" again.
    func testAnUndecryptableImageDoesNotReopenItsConversation() async throws {
        let store = try XCTUnwrap(store)
        let file = try store.storeOutgoing(plaintext: Data("photo".utf8))
        try shares.insert([.image(file: file, contentType: "image/png", byteCount: 5)], conversationID: "chat")
        let url = try XCTUnwrap(store.url(for: file.fileID))
        try Data(repeating: 0, count: 64).write(to: url)
        let inbox = ShareInbox()
        let first = try await inbox.placePending(using: drain())
        XCTAssertEqual(first, "chat")
        let taken = await inbox.takeImage(for: "chat")
        XCTAssertNil(taken)

        let next = try await inbox.placePending(using: drain())

        XCTAssertNil(next, "a share that cannot be decrypted names no conversation to open")
        XCTAssertEqual(try shares.pending().count, 1, "it stays pending")
    }

    func testAShareThatCannotBePlacedStaysPending() async throws {
        let missing = AttachmentLocalFile(
            fileID: UUID().uuidString.lowercased(),
            key: Data(repeating: 1, count: 32),
            nonce: Data(repeating: 2, count: 12)
        )
        try shares.insert([.image(file: missing, contentType: "image/jpeg", byteCount: 3)], conversationID: "chat")
        let inbox = ShareInbox()

        let target = try await inbox.placePending(using: drain())

        XCTAssertNil(target)
        XCTAssertEqual(try shares.pending().count, 1)
        let taken = await inbox.takeImage(for: "chat")
        XCTAssertNil(taken)
    }

    /// Red while every pending row closed the open conversation: a share that already failed to place (an unreadable
    /// image, a second image for a screen holding one) closed the open chat on every activation.
    func testAShareThatCouldNotBePlacedNeverClosesTheOpenScreenAgain() async throws {
        let missing = AttachmentLocalFile(
            fileID: UUID().uuidString.lowercased(),
            key: Data(repeating: 1, count: 32),
            nonce: Data(repeating: 2, count: 12)
        )
        try shares.insert([.image(file: missing, contentType: "image/jpeg", byteCount: 3)], conversationID: "chat")
        let inbox = ShareInbox()
        let arrived = try await inbox.hasUntriedShare(using: drain())
        XCTAssertTrue(arrived, "a share not yet tried closes the open screen once, so it can be placed")

        _ = try await inbox.placePending(using: drain())
        let again = try await inbox.hasUntriedShare(using: drain())

        XCTAssertFalse(again)
        XCTAssertEqual(try shares.pending().count, 1, "it stays pending for a later pass on the chat list")
    }

    /// Red before the sweep read `pending_shares`: the pending image's sealed file was an "orphan" and was deleted.
    func testTheOrphanSweepKeepsAPendingSharesSealedFile() throws {
        let store = try XCTUnwrap(store)
        let pending = try store.storeOutgoing(plaintext: Data("shared".utf8))
        let orphan = try store.storeOutgoing(plaintext: Data("orphan".utf8))
        try shares.insert([.image(file: pending, contentType: "image/jpeg", byteCount: 6)], conversationID: "chat")

        let removed = try EncryptedAttachmentFileRemover(store: store)
            .removeOrphans(in: XCTUnwrap(database), now: Date().addingTimeInterval(2 * 60 * 60))

        XCTAssertEqual(removed, [orphan.fileID])
        XCTAssertEqual(try store.read(pending), Data("shared".utf8))
    }

    func testTheSharedDraftMergeRule() {
        XCTAssertEqual(ConversationModel.sharedDraft(stored: nil, appending: "a"), "a")
        XCTAssertEqual(ConversationModel.sharedDraft(stored: "  ", appending: "a"), "a")
        XCTAssertEqual(ConversationModel.sharedDraft(stored: "hi", appending: "a"), "hi\na")
        XCTAssertEqual(ConversationModel.sharedDraft(stored: "hi\na", appending: "a"), "hi\na")
    }

    func testNothingPendingOpensNothing() async throws {
        let inbox = ShareInbox()

        let target = try await inbox.placePending(using: drain())
        let waiting = try await inbox.hasUntriedShare(using: drain())

        XCTAssertNil(target)
        XCTAssertFalse(waiting)
    }
}
