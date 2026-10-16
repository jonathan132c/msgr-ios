import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-5.5-IOS: attachment messages in the store — an incoming one is applied `pending` with its guid in one
/// transaction; the screen sees descriptors without keys; stored / failed drop the transport key; view-once is
/// consumed once; the chat list summarizes a caption-less attachment.
final class MessageStoreAttachmentTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private var directory: URL?
    private var database: MsgrDatabase?
    private var store: MessageStore?
    private var conversations: ConversationStore?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        let database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
        self.database = database
        store = MessageStore(database: database)
        conversations = ConversationStore(database: database)
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func file(
        contentType: String = "image/jpeg",
        viewOnce: Bool = false,
        durationMs: Int64? = nil,
        fileName: String? = nil
    ) -> NewAttachment {
        NewAttachment(
            remoteID: "0F8E2A64-5B3C-4D1E-9A7F-2C6B8D4E1A35",
            contentType: contentType,
            fileName: fileName,
            size: 1234,
            durationMs: durationMs,
            width: 640,
            height: 480,
            viewOnce: viewOnce,
            digest: Data(repeating: 0x22, count: 32),
            transportKey: Data(repeating: 0x11, count: 32),
            transportNonce: Data(repeating: 0x33, count: 12),
            state: .pending
        )
    }

    private func applyAttachment(_ files: [NewAttachment], body: String? = nil) throws -> (String, String) {
        let outcome = try XCTUnwrap(store).apply(
            .attachment(timestamp: 77, body: body, attachments: files),
            guid: UUID().uuidString,
            sourceAci: Self.peer,
            sourceDeviceId: 1,
            receivedAt: 1000
        )
        guard case let .storedAttachment(messageID, conversationID) = outcome else {
            XCTFail("expected .storedAttachment, got \(outcome)")
            throw UnexpectedOutcome()
        }
        return (messageID, conversationID)
    }

    func testAnIncomingAttachmentIsAppliedPendingAndTheScreenSeesNoKey() throws {
        let store = try XCTUnwrap(store)
        // An accepted chat (MSGR-5.7-IOS): one an incoming envelope creates is a pending request, never listed.
        _ = try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: Self.peer)
        let (messageID, conversationID) = try applyAttachment(
            [Self.file(), Self.file(contentType: "audio/mp4", durationMs: 42000)],
            body: "look"
        )

        let records = try store.attachments(messageID: messageID)
        XCTAssertEqual(records.map(\.position), [0, 1])
        XCTAssertEqual(records.first?.state, .pending)
        XCTAssertEqual(records.first?.remoteID, "0f8e2a64-5b3c-4d1e-9a7f-2c6b8d4e1a35")
        XCTAssertEqual(records.first?.transportKey, Data(repeating: 0x11, count: 32))
        XCTAssertEqual(try store.pendingDownloads().count, 2)
        XCTAssertEqual(try store.pendingDownloads(conversationID: "elsewhere").count, 0)

        let message = try XCTUnwrap(store.snapshot(conversationID: conversationID).messages.first)
        XCTAssertEqual(message.body, "look")
        XCTAssertEqual(message.kind, .text)
        XCTAssertEqual(message.attachments.map(\.presentation), [.image, .voice])
        XCTAssertEqual(message.attachments.last?.durationMs, 42000)
        XCTAssertEqual(
            try ConversationStore(database: XCTUnwrap(database)).snapshot(ChatListQuery()).entries.first?.unreadCount,
            1
        )
        // The descriptor has no key, nonce, digest or remote id to leak.
        let labels = try Mirror(reflecting: XCTUnwrap(message.attachments.first)).children.compactMap(\.label)
        XCTAssertFalse(labels.contains { $0.lowercased().contains("key") || $0.contains("remote") || $0 == "digest" })
        // Read receipts name it like a text.
        XCTAssertEqual(try store.unreadIncoming(conversationID: conversationID).map(\.id), [messageID])
    }

    func testStoredAndFailedDropTheTransportKey() throws {
        let store = try XCTUnwrap(store)
        let (messageID, _) = try applyAttachment([Self.file(), Self.file()])
        let file = AttachmentLocalFile(
            fileID: UUID().uuidString,
            key: Data(repeating: 9, count: 32),
            nonce: Data(count: 12)
        )

        XCTAssertTrue(try store.markStored(messageID: messageID, position: 0, file: file))
        XCTAssertFalse(try store.markStored(messageID: messageID, position: 0, file: file), "stored twice")
        try store.markFailed(messageID: messageID, position: 1)

        let records = try store.attachments(messageID: messageID)
        XCTAssertEqual(records.map(\.state), [.stored, .failed])
        XCTAssertEqual(records.map(\.transportKey), [nil, nil])
        XCTAssertEqual(records.first?.localFile, file)
        XCTAssertEqual(try store.pendingDownloads(), [])
    }

    func testAViewOnceFileIsConsumedOnce() throws {
        let store = try XCTUnwrap(store)
        let (messageID, conversationID) = try applyAttachment([Self.file(viewOnce: true)])
        let file = AttachmentLocalFile(fileID: UUID().uuidString, key: Data(count: 32), nonce: Data(count: 12))
        XCTAssertFalse(try store.markConsumed(messageID: messageID, position: 0), "consumed before it was stored")
        try store.markStored(messageID: messageID, position: 0, file: file)

        XCTAssertTrue(try store.markConsumed(messageID: messageID, position: 0))
        XCTAssertFalse(try store.markConsumed(messageID: messageID, position: 0))

        let record = try store.attachment(messageID: messageID, position: 0)
        XCTAssertEqual(record.state, .consumed)
        XCTAssertNil(record.localFile, "a consumed file kept its key")
        XCTAssertEqual(
            try store.snapshot(conversationID: conversationID).messages.first?.attachments.first?.state,
            .consumed
        )
    }

    func testAnOutgoingAttachmentAndItsWaveform() throws {
        let store = try XCTUnwrap(store)
        let conversation = try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: Self.peer)
        var voice = Self.file(contentType: "audio/mp4", durationMs: 42000)
        voice.transportKey = nil
        voice.transportNonce = nil
        voice.state = .stored
        let id = try store.insertOutgoingAttachment(
            conversationID: conversation,
            body: nil,
            attachments: [voice],
            timestamp: 90
        )
        try store.setWaveform(messageID: id, position: 0, bars: Array(0 ..< 24))

        let message = try XCTUnwrap(store.snapshot(conversationID: conversation).messages.first)
        XCTAssertEqual(message.direction, .outgoing)
        XCTAssertNil(message.body)
        XCTAssertEqual(message.attachments.first?.waveform, Array(0 ..< 24))
        XCTAssertEqual(try store.pendingDownloads(), [], "an outgoing file is never downloaded")
        XCTAssertThrowsError(
            try store.insertOutgoingAttachment(conversationID: "nope", body: nil, attachments: [voice], timestamp: 1)
        )
    }

    func testTheChatListSummarizesACaptionlessAttachment() throws {
        // An accepted chat (MSGR-5.7-IOS): one an incoming envelope creates is a pending request, never listed.
        _ = try XCTUnwrap(conversations).openOrCreateDirectConversation(aci: Self.peer)
        _ = try applyAttachment([Self.file(viewOnce: true)])
        let entry = try XCTUnwrap(ConversationStore(database: XCTUnwrap(database)).snapshot(ChatListQuery()).entries
            .first)
        XCTAssertNil(entry.latestBody)
        XCTAssertEqual(entry.latestAttachment, .viewOncePhoto)

        XCTAssertEqual(
            AttachmentSummary(contentType: "audio/mp4", durationMs: 1, viewOnce: false, fileName: nil),
            .voiceMessage
        )
        XCTAssertEqual(
            AttachmentSummary(contentType: "application/pdf", durationMs: nil, viewOnce: false, fileName: "a.pdf"),
            .file(name: "a.pdf")
        )
        XCTAssertEqual(
            AttachmentSummary(contentType: "image/png", durationMs: nil, viewOnce: false, fileName: nil),
            .photo
        )
    }
}

/// A guard that must fail the test (never skip it) when `apply` does not store the attachment.
private struct UnexpectedOutcome: Error {}
