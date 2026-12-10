import CryptoKit
import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// AC3: sending a ~1 MiB photo runs POST /attachments/upload-url, then PUT <uploadUrl> with exactly the ciphertext,
/// then
/// PUT /messages/{aci}, and the recipient's identity decrypts an attachment document naming a 32-byte key and the
/// ciphertext's SHA-256. Over the cap nothing is requested; a 429 from upload-url surfaces its retryAfter.
final class AttachmentSendTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testAPhotoIsUploadedAsCiphertextBeforeTheMessageThatCarriesItsKey() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        // Bob knows Alice: an accepted chat, so his delivery receipt is not held (MSGR-5.7-IOS).
        _ = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)

        let photo = try AttachmentFixture.photo()
        XCTAssertGreaterThan(photo.count, 900_000, "the fixture photo is about 1 MiB")
        let stripped = try ImageMetadataStripper.strip(photo)
        let expectedLength = AttachmentLimits.sealedSize(plaintextCount: Int64(stripped.data.count))
        let id = UUID().uuidString.lowercased()
        AttachmentFixture.scriptUpload(alice, id: id, contentLength: expectedLength)

        let sentID = try await AttachmentFixture.sender(for: alice, root: root).sendAttachment(
            conversationID: alice.conversations.openOrCreateDirectConversation(aci: bob.aci),
            source: Self.heicPhoto(photo)
        )

        // The order: upload URL, then the object PUT, then the message (GET /keys is session setup in between).
        let routes = alice.server.requests.map(RouteStubURLProtocol.route(of:)).filter { !$0.hasPrefix("GET /v1/keys") }
        XCTAssertEqual(
            routes,
            [
                AttachmentFixture.uploadURLRoute,
                "PUT \(AttachmentFixture.objectPath(id))",
                alice.putMessages(to: bob.aci),
            ]
        )

        // The upload-url body names the exact ciphertext length, and the PUT body is that many bytes.
        let requested = try JSONDecoder().decode(
            AttachmentUploadURLRequest.self,
            from: XCTUnwrap(alice.server.requests(AttachmentFixture.uploadURLRoute).first?.httpBody)
        )
        let put = try XCTUnwrap(alice.server.requests("PUT \(AttachmentFixture.objectPath(id))").first)
        let ciphertext = try XCTUnwrap(put.httpBody)
        XCTAssertEqual(requested.contentLength, expectedLength)
        XCTAssertEqual(Int64(ciphertext.count), expectedLength)
        XCTAssertNil(put.value(forHTTPHeaderField: "Authorization"), "the presigned PUT carried the device credential")
        XCTAssertEqual(put.url?.query(), "X-Amz-Signature=abc")
        XCTAssertNil(ciphertext.range(of: stripped.data.prefix(64)), "plaintext reached the object store")

        // The recipient decrypts the envelope to an attachment naming the key and the ciphertext's digest.
        try await assertRecipientDecrypts(
            bob: bob,
            envelope: MessagingFixture.lastEnvelope(from: alice, to: bob),
            ciphertext: ciphertext,
            id: id,
            plaintext: stripped.data
        )

        // The sender's row: sent, and a view-once original is never kept.
        let sent = try XCTUnwrap(alice.messages.attachments(messageID: sentID).first)
        XCTAssertEqual(sent.state, .consumed)
        XCTAssertNil(sent.localFile)
        XCTAssertNil(sent.transportKey, "the sender stores no transport key")
        XCTAssertEqual(try MessagingFixture.column(alice.database, "status", messageID: sentID) as String?, "sent")
    }

    /// `photo` as the library hands it over: a HEIC name and type, view once.
    private static func heicPhoto(_ photo: Data) -> OutgoingAttachmentSource {
        OutgoingAttachmentSource(
            content: .data(photo),
            contentType: "image/heic",
            fileName: "IMG_0001.HEIC",
            durationMs: nil,
            viewOnce: true
        )
    }

    /// Bob's processor turns the envelope into a pending attachment whose transport key (32 bytes) and nonce open
    /// `ciphertext` to `plaintext`, and whose digest is the SHA-256 of `ciphertext`.
    private func assertRecipientDecrypts(
        bob: MessagingParty,
        envelope: IncomingEnvelope,
        ciphertext: Data,
        id: String,
        plaintext: Data
    ) async throws {
        let outcome = try await bob.processor.process(envelope)
        guard case let .storedAttachment(bobMessageID, receiptSent) = outcome else {
            return XCTFail("unexpected \(outcome)")
        }
        XCTAssertEqual(receiptSent, .sent)
        let received = try XCTUnwrap(bob.messages.attachments(messageID: bobMessageID).first)
        XCTAssertEqual(received.transportKey?.count, 32)
        XCTAssertEqual(received.transportNonce?.count, 12)
        XCTAssertEqual(received.digest, Data(SHA256.hash(data: ciphertext)))
        XCTAssertEqual(received.remoteID, id)
        XCTAssertEqual(received.contentType, "image/jpeg", "every image is sent as a re-encoded JPEG")
        XCTAssertEqual(received.fileName, "IMG_0001.jpg")
        XCTAssertEqual(received.size, Int64(plaintext.count))
        XCTAssertTrue(received.viewOnce)
        XCTAssertEqual(received.state, .pending)
        let key = try XCTUnwrap(received.transportKey)
        let nonce = try XCTUnwrap(received.transportNonce)
        XCTAssertEqual(try AttachmentCipher.open(ciphertext, key: key, nonce: nonce), plaintext)
    }

    func testANonViewOnceFileIsKeptLocallyUnderItsOwnKey() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        let payload = Data("a small pdf".utf8)
        let id = UUID().uuidString.lowercased()
        AttachmentFixture.scriptUpload(
            alice,
            id: id,
            contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(payload.count))
        )
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        let sender = AttachmentFixture.sender(for: alice, root: root)

        let sentID = try await sender.sendAttachment(
            conversationID: conversation,
            body: "notes",
            source: OutgoingAttachmentSource(
                content: .data(payload),
                contentType: "application/pdf",
                fileName: "notes.pdf",
                durationMs: nil,
                viewOnce: false
            )
        )

        let sent = try XCTUnwrap(alice.messages.attachments(messageID: sentID).first)
        XCTAssertEqual(sent.state, .stored)
        let local = try XCTUnwrap(sent.localFile)
        let store = AttachmentFixture.store(for: alice, root: root)
        XCTAssertEqual(try store.read(local), payload)
        let outbox = try FileManager.default.contentsOfDirectory(atPath: store.outbox.path)
        XCTAssertEqual(outbox, [], "the outbox ciphertext was not deleted")
    }

    func testSelectedVideoUsesTheEncryptedDirectSendAndExpiresFromSend() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        let bobChat = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)
        let aliceChat = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        let original = try await StoryMovieFixture.movie(in: root)
        let id = UUID().uuidString.lowercased()
        AttachmentFixture.scriptUpload(alice, id: id, contentLength: Int64(original.count))
        let sender = AttachmentFixture.sender(for: alice, root: root)

        let sent = try await sender.sendAttachment(conversationID: aliceChat, source: OutgoingAttachmentSource(
            content: .data(original), contentType: "video/quicktime", fileName: nil, durationMs: nil,
            viewOnce: false, isExpiringVideo: true
        ))
        guard case let .storedAttachment(received, _) = try await bob.processor.process(
            MessagingFixture.lastEnvelope(from: alice, to: bob)
        ) else { return XCTFail("The recipient did not get a video") }

        let persisted = try XCTUnwrap(alice.messages.snapshot(conversationID: aliceChat).messages.first)
        let deadline = persisted.timestamp + 86_400_000
        XCTAssertEqual(try MessagingFixture.column(alice.database, "expires_at", messageID: sent) as Int64?, deadline)
        XCTAssertEqual(try MessagingFixture.column(bob.database, "expires_at", messageID: received) as Int64?, deadline)
        XCTAssertEqual(
            try bob.messages.snapshot(conversationID: bobChat).messages.first?.attachments.first?.presentation,
            .video
        )
        XCTAssertNil(try bob.messages.timerSeconds(conversationID: bobChat))
        let attachment = try XCTUnwrap(alice.messages.attachments(messageID: sent).first)
        let file = try XCTUnwrap(attachment.localFile)
        let clip = try AttachmentFixture.store(for: alice, root: root).read(file)
        XCTAssertNil(clip.range(of: Data(StoryMovieFixture.location.utf8)))
    }

    func testAFileOverTheCapIsRefusedBeforeAnyRequest() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        // Exactly 100 MiB of plaintext (sparse): it seals to 100 MiB + 1 600 bytes, over the server's cap.
        let large = root.appendingPathComponent("large.bin")
        XCTAssertTrue(FileManager.default.createFile(atPath: large.path, contents: nil))
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(AttachmentLimits.maxCiphertextBytes))
        try handle.close()

        do {
            try await AttachmentFixture.sender(for: alice, root: root).sendAttachment(
                conversationID: conversation,
                source: OutgoingAttachmentSource(
                    content: .file(large),
                    contentType: "application/octet-stream",
                    fileName: "large.bin",
                    durationMs: nil,
                    viewOnce: false
                )
            )
            XCTFail("a file over the cap was sent")
        } catch {
            XCTAssertEqual(error as? MessageSendFailure, .attachmentTooLarge)
        }
        XCTAssertEqual(alice.server.requests.count, 0, "a request was made for a file over the cap")
    }

    func testARateLimitedUploadURLSurfacesItsRetryAfter() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        alice.server.on(AttachmentFixture.uploadURLRoute, .json(429, #"{"retryAfter":60}"#))

        do {
            try await AttachmentFixture.sender(for: alice, root: root).sendAttachment(
                conversationID: conversation,
                source: OutgoingAttachmentSource(
                    content: .data(Data([1, 2, 3])),
                    contentType: "text/plain",
                    fileName: "a.txt",
                    durationMs: nil,
                    viewOnce: false
                )
            )
            XCTFail("a rate-limited upload was sent")
        } catch {
            XCTAssertEqual(error as? MessageSendFailure, .rateLimited(retryAfter: 60))
        }
        XCTAssertEqual(
            alice.server.requests.map(RouteStubURLProtocol.route(of:)),
            [AttachmentFixture.uploadURLRoute],
            "nothing was PUT or sent after the 429"
        )
        let rows = try alice.messages.snapshot(conversationID: conversation).messages
        XCTAssertEqual(rows, [], "no row is stored for an upload that never happened")
    }

    func testAnInsecureUploadURLIsRefused() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        let conversation = try alice.conversations.openOrCreateDirectConversation(aci: bob.aci)
        let id = UUID().uuidString.lowercased()
        alice.server.on(
            AttachmentFixture.uploadURLRoute,
            .json(200, #"{"attachmentId":"\#(id)","uploadUrl":"http://objects.test/x","uploadHeaders":{}}"#)
        )

        do {
            try await AttachmentFixture.sender(for: alice, root: root).sendAttachment(
                conversationID: conversation,
                source: OutgoingAttachmentSource(
                    content: .data(Data([1])),
                    contentType: "text/plain",
                    fileName: nil,
                    durationMs: nil,
                    viewOnce: false
                )
            )
            XCTFail("an http upload URL was used")
        } catch {
            XCTAssertEqual(error as? MessageSendFailure, .attachmentUploadFailed)
        }
        XCTAssertEqual(alice.server.requests.count, 1)
    }
}
