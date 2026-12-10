import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-5.9-IOS: `ConversationModel`'s image viewer over a real encrypted temp database seeded with the Conversation
/// artboard, its view-once photo and voice note, and an ordinary stored photo; the local file access is a fake that
/// records every read. Every wait is on the model's own observed change or the fake's recorded call, bounded.
@MainActor
final class ConversationModelImageViewerTests: XCTestCase {
    /// The seeded attachment rows' message ids.
    private struct SeededIDs {
        let viewOnce: String
        let voice: String
        let photo: String
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var directory: URL?
    private var database: MsgrDatabase?
    private var messages: MessageStore?
    private var model: ConversationModel?
    private var ids: SeededIDs?
    private let messaging = RecordingMessaging()
    private let access = FakeAttachmentAccess()

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationModelImageViewerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        self.database = database
        let messages = MessageStore(database: database)
        self.messages = messages
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database),
            messages: messages,
            calendar: Self.calendar
        )
        func file() -> AttachmentLocalFile {
            AttachmentLocalFile(fileID: UUID().uuidString, key: Data(count: 32), nonce: Data(count: 12))
        }
        let seeded = try ConversationFixture.seedAttachments(
            messages: messages,
            calendar: Self.calendar,
            viewOncePhoto: file(),
            voice: file()
        )
        let photo = try ConversationFixture.seedPhoto(messages: messages, calendar: Self.calendar, photo: file())
        ids = SeededIDs(viewOnce: seeded.viewOnce, voice: seeded.voice, photo: photo)
        model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: messaging,
            attachments: access,
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB")
        )
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        messages = nil
        try database?.close()
        database = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func started() async throws -> ConversationModel {
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the seeded conversation loads") { model.phase == .ready && model.rows.count == 7 }
        return model
    }

    /// Opens the seeded ordinary photo and waits until its bytes are shown.
    private func openedPhoto() async throws -> (ConversationModel, String) {
        let model = try await started()
        let photo = try XCTUnwrap(ids).photo
        model.openImage(messageID: photo, position: 0)
        await waitUntil("the photo is shown") { model.imageViewerContent == .loaded(Data([1, 2, 3])) }
        return (model, photo)
    }

    private func waitForImageReads(_ count: Int) async {
        let read = expectation(description: "\(count) image read(s)")
        access.fulfill(read, whenImageReads: count)
        await fulfillment(of: [read], timeout: 1)
    }

    // MARK: - Opening

    func testOnlyAPendingOrdinaryIncomingPhotoCanRequestADownloadRetry() async throws {
        let model = try await started()
        let messages = try XCTUnwrap(messages)
        let outcome = try messages.apply(
            .attachment(timestamp: 1000, body: nil, attachments: [NewAttachment(
                remoteID: UUID().uuidString.lowercased(), contentType: "image/jpeg", size: 100,
                digest: Data(count: 32), transportKey: Data(count: 32), transportNonce: Data(count: 12), state: .pending
            )]),
            guid: UUID().uuidString, sourceAci: ConversationFixture.peerAci, sourceDeviceId: 1, receivedAt: 1000
        )
        guard case let .storedAttachment(messageID, _) = outcome else {
            return XCTFail("the pending image was not stored")
        }
        await waitUntil("the pending photo reaches the model") { model.rows.contains { $0.id == messageID } }
        XCTAssertTrue(model.isRetryableMediaDownload(messageID: messageID, position: 0))
        await model.retryMediaDownload(messageID: messageID, position: 0)
        XCTAssertEqual(messaging.calls.filter {
            if case .retryAttachment = $0 {
                return true
            }
            return false
        }, [.retryAttachment(messageID: messageID, position: 0)])
        let ids = try XCTUnwrap(ids)
        await model.retryMediaDownload(messageID: ids.photo, position: 0)
        await model.retryMediaDownload(messageID: ids.viewOnce, position: 0)
        try messages.markFailed(messageID: messageID, position: 0)
        await waitUntil("the failed photo reaches the model") {
            model.rows.first(where: { $0.id == messageID })?.attachments.first?.kind == .unavailable
                && !model.isRetryableMediaDownload(messageID: messageID, position: 0)
        }
        await model.retryMediaDownload(messageID: messageID, position: 0)
        XCTAssertEqual(messaging.calls.filter {
            if case .retryAttachment = $0 {
                return true
            }
            return false
        }.count, 1, "stored, view-once and permanently failed files must not fetch again")
    }

    func testTheSeededPhotoIsAnOpenableThumbnail() async throws {
        let model = try await started()
        let row = try XCTUnwrap(model.rows.first { $0.id == ids?.photo })
        XCTAssertEqual(row.attachments.first?.kind, .photo)
        XCTAssertEqual(row.attachments.first?.label, "Photo")
    }

    func testAStoredPhotoOpensLoadingThenShowsItsBytesFromTheLocalStore() async throws {
        let model = try await started()
        let photo = try XCTUnwrap(ids).photo
        model.openImage(messageID: photo, position: 0)

        XCTAssertEqual(model.imageViewer, ImageViewerPresentation(messageID: photo, position: 0))
        XCTAssertEqual(model.imageViewerContent, .loading, "the viewer opens on its loading state")
        await waitUntil("the photo is shown") { model.imageViewerContent == .loaded(Data([1, 2, 3])) }
        XCTAssertEqual(access.imageReads, ["\(photo)#0"])
        XCTAssertEqual(access.consumedMessages, [], "the generic viewer consumed something")
    }

    func testASecondOpenWhileTheViewerIsUpIsIgnored() async throws {
        let (model, photo) = try await openedPhoto()
        model.openImage(messageID: photo, position: 0)
        XCTAssertEqual(model.imageViewerContent, .loaded(Data([1, 2, 3])), "a second tap restarted the load")
        XCTAssertEqual(access.imageReads.count, 1)
    }

    func testAnOpenableViewOncePhotoNeverOpensInTheImageViewer() async throws {
        let model = try await started()
        let viewOnce = try XCTUnwrap(ids).viewOnce
        model.openImage(messageID: viewOnce, position: 0)

        XCTAssertNil(model.imageViewer, "a view-once photo opened in the generic viewer")
        XCTAssertEqual(access.imageReads, [], "a view-once photo was decrypted without being consumed")
        XCTAssertEqual(access.consumedMessages, [])
    }

    func testAConsumedViewOncePhotoCannotBeReopenedThroughTheImageViewer() async throws {
        let model = try await started()
        let viewOnce = try XCTUnwrap(ids).viewOnce
        let messages = try XCTUnwrap(messages)
        XCTAssertTrue(try messages.markConsumed(messageID: viewOnce, position: 0))
        await waitUntil("the bubble reads opened") {
            model.rows.first { $0.id == viewOnce }?.attachments.first?.label == "View-once photo · opened"
        }

        model.openImage(messageID: viewOnce, position: 0)
        model.openViewOnce(messageID: viewOnce)

        XCTAssertNil(model.imageViewer)
        XCTAssertNil(model.viewOnce)
        XCTAssertEqual(access.imageReads, [])
        XCTAssertEqual(access.consumedMessages, [], "the consumed photo was opened again")
    }

    func testAnythingButAStoredPhotoIsIgnored() async throws {
        let model = try await started()
        let ids = try XCTUnwrap(ids)
        model.openImage(messageID: ids.voice, position: 0)
        model.openImage(messageID: ids.photo, position: 1)
        model.openImage(messageID: ConversationFixture.callMeID, position: 0)
        model.openImage(messageID: "unknown", position: 0)
        XCTAssertNil(model.imageViewer)
        XCTAssertEqual(access.imageReads, [])
    }

    // MARK: - Failure and retry

    func testAFailedReadOffersTryAgainWhichReadsOnceMore() async throws {
        let model = try await started()
        let photo = try XCTUnwrap(ids).photo
        access.failNextImageReads(1)
        model.openImage(messageID: photo, position: 0)
        await waitUntil("the retry state") { model.imageViewerContent == .failed }
        XCTAssertNotNil(model.imageViewer, "a failed read closed the viewer")

        model.retryImage()

        await waitUntil("the photo is shown after the retry") { model.imageViewerContent == .loaded(Data([1, 2, 3])) }
        XCTAssertEqual(access.imageReads, ["\(photo)#0", "\(photo)#0"])
    }

    func testTryAgainDoesNothingUnlessTheReadFailed() async throws {
        let (model, _) = try await openedPhoto()
        model.retryImage()
        XCTAssertEqual(model.imageViewerContent, .loaded(Data([1, 2, 3])))
        XCTAssertEqual(access.imageReads.count, 1)
    }

    // MARK: - Closing

    func testClosingDropsTheDecryptedBytes() async throws {
        let (model, _) = try await openedPhoto()
        model.closeImageViewer()
        XCTAssertNil(model.imageViewer)
        XCTAssertEqual(model.imageViewerContent, .loading, "the decrypted bytes outlived the viewer")
    }

    func testAReadThatFinishesAfterCloseIsNotShown() async throws {
        let model = try await started()
        let photo = try XCTUnwrap(ids).photo
        model.openImage(messageID: photo, position: 0)
        model.closeImageViewer()
        await waitForImageReads(1)
        // The next open of the same photo starts from loading, not from the abandoned read.
        model.openImage(messageID: photo, position: 0)
        XCTAssertEqual(model.imageViewerContent, .loading)
        await waitUntil("the reopened photo is shown") { model.imageViewerContent == .loaded(Data([1, 2, 3])) }
    }

    func testStoppingTheScreenClosesTheViewer() async throws {
        // A direct teardown drops the bytes too (the app-lock path itself is ConversationAttachmentUITests').
        let (model, _) = try await openedPhoto()
        model.stop()
        XCTAssertNil(model.imageViewer)
        XCTAssertEqual(model.imageViewerContent, .loading)
    }

    func testTheCoverHidingTheScreenKeepsTheViewerOpenAndObserving() async throws {
        // On iOS presenting the viewer's full-screen cover fires the screen's onDisappear; that must neither close the
        // viewer nor stop the observation that closes it on expiry / Delete for me.
        let (model, photo) = try await openedPhoto()
        model.screenDisappeared()
        XCTAssertEqual(model.imageViewer, ImageViewerPresentation(messageID: photo, position: 0))
        XCTAssertEqual(model.imageViewerContent, .loaded(Data([1, 2, 3])), "the cover's own presentation closed it")
        XCTAssertFalse(model.isVisible)

        model.deleteForMe(messageID: photo)
        await waitUntil("the deleted photo's viewer still closes") { model.imageViewer == nil }
        XCTAssertEqual(model.imageViewerContent, .loading)
    }

    func testDeletingThePhotoForMeClosesTheViewer() async throws {
        let (model, photo) = try await openedPhoto()
        model.deleteForMe(messageID: photo)
        await waitUntil("the deleted photo's viewer closes") { model.imageViewer == nil }
        XCTAssertEqual(model.imageViewerContent, .loading)
        XCTAssertFalse(model.rows.contains { $0.id == photo })
    }

    func testAnExpiredPhotoClosesTheViewer() async throws {
        let (model, photo) = try await openedPhoto()
        let database = try XCTUnwrap(database)
        let messages = try XCTUnwrap(messages)
        try await database.queue.write { db in
            try db.execute(sql: "UPDATE messages SET expires_at = ? WHERE id = ?", arguments: [1000, photo])
        }
        _ = try messages.deleteExpired(now: Date(timeIntervalSince1970: 2))
        await waitUntil("the expired photo's viewer closes") { model.imageViewer == nil }
        XCTAssertEqual(model.imageViewerContent, .loading)
    }

    func testOtherSnapshotsLeaveTheViewerOpen() async throws {
        let (model, photo) = try await openedPhoto()
        model.deleteForMe(messageID: ConversationFixture.callMeID)
        await waitUntil("another message is deleted") { !model.rows.contains { $0.id == ConversationFixture.callMeID } }
        XCTAssertEqual(model.imageViewer, ImageViewerPresentation(messageID: photo, position: 0))
        XCTAssertEqual(model.imageViewerContent, .loaded(Data([1, 2, 3])))
    }
}
