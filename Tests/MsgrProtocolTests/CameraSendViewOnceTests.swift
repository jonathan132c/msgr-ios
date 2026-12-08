import CryptoKit
import Foundation
import ImageIO
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-31.15-IOS AC3 over real parties (LibSignalClient sessions, encrypted stores, the stub relay and object store):
/// Rose sends ONE view-once capture — a photo carrying GPS, EXIF, TIFF and an Apple maker note — to two chats through
/// the single camera send pipeline (`sendCaptureToMany`). Exactly one upload reaches the object store; each chat gets
/// its own encrypted message whose decrypted pointer is the same and says view once; the uploaded plaintext carries
/// none of the metadata; nothing the process logs carries image bytes, the caption or a recipient. The sender keeps
/// no copy of a view-once original, and the pipeline refuses a view-once My story leg outright.
final class CameraSendViewOnceTests: XCTestCase {
    private var directory: URL?
    private let caption = "once-caption-4c9d1b"

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Scene {
        let rose: MessagingParty
        let sender: MessageSender
        let peers: [MessagingParty]
        let chats: [String]
        let root: URL
    }

    /// Rose and two accepted peers (Mara, Dad), each with a session Rose can open.
    private func scene() async throws -> Scene {
        let root = try XCTUnwrap(directory)
        let rose = try MessagingFixture.party("rose", in: root)
        var peers: [MessagingParty] = []
        var chats: [String] = []
        for name in ["mara", "dad"] {
            let peer = try MessagingFixture.party(name, in: root)
            try await MessagingFixture.connect(rose, to: peer, upload: MessagingFixture.publish(peer))
            try chats.append(rose.conversations.openOrCreateDirectConversation(aci: peer.aci))
            peers.append(peer)
        }
        return Scene(
            rose: rose, sender: AttachmentFixture.sender(for: rose, root: root), peers: peers, chats: chats,
            root: root
        )
    }

    private static func viewOnce(_ photo: Data) -> OutgoingAttachmentSource {
        OutgoingAttachmentSource(
            content: .data(photo), contentType: "image/jpeg", fileName: nil, durationMs: nil, viewOnce: true
        )
    }

    /// `recipient`'s attachment pointer from Rose's LAST 1:1 message to it, decrypted through its own identity.
    private func pointer(from rose: MessagingParty, to recipient: MessagingParty) throws -> ContentDocument.Attachment {
        let envelope = try MessagingFixture.lastEnvelope(from: rose, to: recipient)
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: envelope.content),
            from: ProtocolAddress(name: rose.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: recipient.aci, deviceId: UInt32(recipient.deviceId)),
            sessionStore: recipient.party.store,
            identityStore: recipient.party.store,
            preKeyStore: recipient.party.store,
            signedPreKeyStore: recipient.party.store,
            kyberPreKeyStore: recipient.party.store,
            context: NullContext()
        )
        let document = try ContentDocument.decode(ContentPadding.unpad(padded))
        guard case let .attachment(_, body, attachments, _, _) = document,
              let file = attachments.first
        else { throw MessageSendFailure.attachmentUploadFailed }
        XCTAssertEqual(body, caption, "the caption travels inside each encrypted message")
        return file
    }

    /// GPS, EXIF, TIFF and maker notes are all in `image` (the fixture's premise, so the test cannot pass vacuously),
    /// or none of them is (the uploaded plaintext).
    private func assertMetadata(in image: Data, present: Bool, line: UInt = #line) throws {
        let properties = try CameraSendStripTests.properties(image)
        let names: [(CFString, String)] = [
            (kCGImagePropertyGPSDictionary, "GPS"), (kCGImagePropertyExifDictionary, "EXIF"),
            (kCGImagePropertyTIFFDictionary, "TIFF"), (kCGImagePropertyMakerAppleDictionary, "maker notes"),
        ]
        for (key, name) in names {
            if present {
                XCTAssertNotNil(properties[key], "the fixture must carry \(name)", line: line)
            } else {
                XCTAssertNil(properties[key], "\(name) survived the send", line: line)
            }
        }
    }

    /// What no log line may carry: the caption, each recipient's aci and conversation id, and a window of each image's
    /// bytes (base64 and hex).
    private func logMarkers(_ scene: Scene, images: [Data]) -> [String] {
        var markers = [caption]
        for (peer, chat) in zip(scene.peers, scene.chats) {
            markers += [peer.aci, chat]
        }
        for bytes in images {
            let window = bytes.dropFirst(32).prefix(24)
            markers += [Data(window).base64EncodedString(), window.map { String(format: "%02x", $0) }.joined()]
        }
        return markers
    }

    // MARK: - AC3: one upload, two encrypted view-once messages with the same pointer, no metadata, no log leak

    func testAViewOncePhotoToTwoChatsIsOneUploadAndTwoViewOnceMessagesWithTheSamePointer() async throws {
        let scene = try await scene()
        let original = try CameraSendStripTests.photoWithMakerNotes()
        try assertMetadata(in: original, present: true)
        let stripped = try ImageMetadataStripper.strip(original).data
        let id = UUID().uuidString.lowercased()
        AttachmentFixture.scriptUpload(
            scene.rose, id: id, contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(stripped.count))
        )
        let markers = logMarkers(scene, images: [original, stripped])

        let capture = try ProcessLogCapture()
        let outcome = try await scene.sender.sendCaptureToMany(
            Self.viewOnce(original), caption: caption, conversationIDs: scene.chats, myStory: false, hd: false,
            groups: nil
        )
        let captured = try await capture.finish()

        XCTAssertEqual(outcome.failedConversationIDs, [])
        XCTAssertEqual(scene.rose.server.requests(AttachmentFixture.uploadURLRoute).count, 1, "one upload-url")
        let puts = scene.rose.server.requests("PUT \(AttachmentFixture.objectPath(id))")
        XCTAssertEqual(puts.count, 1, "one object PUT")
        var pointers: [ContentDocument.Attachment] = []
        for peer in scene.peers {
            XCTAssertEqual(try scene.rose.batches(to: peer.aci).count, 1, "one message per chat")
            try pointers.append(pointer(from: scene.rose, to: peer))
        }
        XCTAssertEqual(pointers.count, 2)
        XCTAssertEqual(pointers[0], pointers[1], "the two chats got different pointers")
        XCTAssertEqual(pointers[0].attachmentId, id, "the pointer does not name the one upload")
        XCTAssertTrue(pointers.allSatisfy(\.viewOnce), "a view-once send arrived as an ordinary photo")

        let ciphertext = try XCTUnwrap(puts.first?.httpBody)
        XCTAssertEqual(pointers[0].digest, Data(SHA256.hash(data: ciphertext)))
        let plaintext = try AttachmentCipher.open(ciphertext, key: pointers[0].key, nonce: pointers[0].nonce)
        try assertMetadata(in: plaintext, present: false)

        for marker in markers {
            XCTAssertFalse(
                captured.all.contains(marker),
                "a captured log carries image bytes, the caption or a recipient (\(marker.prefix(12))…)"
            )
        }
        // Nothing the relay saw outside the one sealed PUT carries the caption or the image bytes in the clear.
        for request in scene.rose.server.requests where request != puts.first {
            let body = request.httpBody ?? Data()
            XCTAssertNil(body.range(of: Data(caption.utf8)), "the caption reached the relay in the clear")
            XCTAssertNil(body.range(of: stripped.dropFirst(32).prefix(24)), "image bytes reached the relay")
        }
    }

    // MARK: - The sender keeps no copy of a view-once original

    func testTheSenderKeepsNoCopyOfAViewOnceCapture() async throws {
        let scene = try await scene()
        let photo = try AttachmentFixture.photo(side: 64)
        let stripped = try ImageMetadataStripper.strip(photo).data
        AttachmentFixture.scriptUpload(
            scene.rose, id: UUID().uuidString.lowercased(),
            contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(stripped.count))
        )

        let outcome = try await scene.sender.sendCaptureToMany(
            Self.viewOnce(photo), caption: nil, conversationIDs: scene.chats, myStory: false, hd: false, groups: nil
        )

        for chat in scene.chats {
            let messageID = try XCTUnwrap(outcome.messageIDs[chat])
            XCTAssertEqual(try MessagingFixture.column(scene.rose.database, "status", messageID: messageID), "sent")
            let row = try XCTUnwrap(scene.rose.messages.attachments(messageID: messageID).first)
            XCTAssertTrue(row.viewOnce)
            XCTAssertEqual(row.state, .consumed, "the sender's row of a view-once photo must read sent, never stored")
            XCTAssertNil(row.localFile, "the sender kept the view-once original")
        }
        let store = AttachmentFixture.store(for: scene.rose, root: scene.root)
        let kept = ((try? FileManager.default.contentsOfDirectory(atPath: store.root.path)) ?? [])
            .filter { UUID(uuidString: $0) != nil }
        XCTAssertEqual(kept, [], "a local copy of the view-once capture is on disk")
    }

    // MARK: - View once is never posted to My story, even if a caller bypasses the review

    func testAViewOnceCaptureForMyStoryIsRefusedBeforeAnyRequest() async throws {
        let scene = try await scene()
        let photo = try AttachmentFixture.photo(side: 64)

        do throws(MessageSendFailure) {
            try await scene.sender.sendCaptureToMany(
                Self.viewOnce(photo), caption: nil, conversationIDs: scene.chats, myStory: true, hd: false,
                groups: nil
            )
            XCTFail("a view-once capture was posted to My story")
        } catch {
            XCTAssertEqual(error, .invalidStory)
        }
        XCTAssertTrue(scene.rose.server.requests(AttachmentFixture.uploadURLRoute).isEmpty, "something was uploaded")
        for chat in scene.chats {
            XCTAssertEqual(try scene.rose.messages.snapshot(conversationID: chat).messages, [], "a row was stored")
        }
    }
}
