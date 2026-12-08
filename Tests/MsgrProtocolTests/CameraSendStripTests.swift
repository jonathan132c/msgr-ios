import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-31.14-IOS AC3: a capture sent through the ONE camera send pipeline (`sendCaptureToMany`) reaches the stubbed
/// relay's object store with none of its metadata. Each test opens the uploaded ciphertext with the key and nonce the
/// recipient's decrypted document carries and reads the plaintext back: a photo with CGImageSource (no GPS, EXIF,
/// TIFF or maker notes), a clip with AVAsset (no metadata item, no location, no creation date). The fixtures are
/// checked to carry that metadata first, so a bypassed strip goes red.
final class CameraSendStripTests: XCTestCase {
    private var directory: URL?

    static var gpsPhoto: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/gps-exif.jpg")
    }

    private static let creationDate = "2026-11-02T09:41:00+0100"

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Rose, her sender and one accepted peer (Mara) and the chat between them.
    private struct Scene {
        let rose: MessagingParty
        let sender: MessageSender
        let mara: MessagingParty
        let chat: String
    }

    private func scene() async throws -> Scene {
        let root = try XCTUnwrap(directory)
        let rose = try MessagingFixture.party("rose", in: root)
        let mara = try MessagingFixture.party("mara", in: root)
        try await MessagingFixture.connect(rose, to: mara, upload: MessagingFixture.publish(mara))
        let chat = try rose.conversations.openOrCreateDirectConversation(aci: mara.aci)
        return Scene(rose: rose, sender: AttachmentFixture.sender(for: rose, root: root), mara: mara, chat: chat)
    }

    /// Sends `source` to Mara's chat and returns the uploaded plaintext, opened with the pointer Mara decrypted.
    private func sendAndOpen(_ source: OutgoingAttachmentSource, plaintextCount: Int) async throws -> Data {
        let scene = try await scene()
        let id = UUID().uuidString.lowercased()
        AttachmentFixture.scriptUpload(
            scene.rose, id: id, contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(plaintextCount))
        )

        try await scene.sender.sendCaptureToMany(
            source, caption: nil, conversationIDs: [scene.chat], myStory: false, hd: false, groups: nil
        )

        let put = try XCTUnwrap(scene.rose.server.requests("PUT \(AttachmentFixture.objectPath(id))").first)
        let ciphertext = try XCTUnwrap(put.httpBody)
        let file = try pointer(from: scene.rose, to: scene.mara)
        XCTAssertEqual(file.digest, Data(SHA256.hash(data: ciphertext)), "the pointer names the uploaded ciphertext")
        // A wrong key fails the AEAD tag: a decrypt failure, distinct from any transport failure.
        let wrongKey = AttachmentCipher.generateKey()
        XCTAssertThrowsError(try AttachmentCipher.open(ciphertext, key: wrongKey, nonce: file.nonce))
        return try AttachmentCipher.open(ciphertext, key: file.key, nonce: file.nonce)
    }

    private func pointer(from rose: MessagingParty, to mara: MessagingParty) throws -> ContentDocument.Attachment {
        let envelope = try MessagingFixture.lastEnvelope(from: rose, to: mara)
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: envelope.content),
            from: ProtocolAddress(name: rose.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: mara.aci, deviceId: UInt32(mara.deviceId)),
            sessionStore: mara.party.store,
            identityStore: mara.party.store,
            preKeyStore: mara.party.store,
            signedPreKeyStore: mara.party.store,
            kyberPreKeyStore: mara.party.store,
            context: NullContext()
        )
        guard case let .attachment(_, _, attachments, _, _) = try ContentDocument.decode(ContentPadding.unpad(padded)),
              let file = attachments.first
        else { throw MessageSendFailure.attachmentUploadFailed }
        return file
    }

    static func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    /// The committed GPS + EXIF + TIFF fixture (Tests/Fixtures/gps-exif.jpg) re-written by ImageIO with an Apple maker
    /// note added (`{MakerApple}`, as an iPhone camera writes it), every other property and the pixels unchanged — so
    /// the photo carries all four kinds of metadata the criterion names. MSGR-31.15-IOS's view-once suite reuses it.
    static func photoWithMakerNotes() throws -> Data {
        let original = try Data(contentsOf: gpsPhoto)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(original as CFData, nil))
        var properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        properties[kCGImagePropertyMakerAppleDictionary] = ["1": 14, "8": [0.1, 0.2, 0.3]] as [String: Any]
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)
        )
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination), "the maker-note fixture could not be written")
        return output as Data
    }

    func testTheSentPhotoHasNoGPSEXIFTIFFOrMakerNotes() async throws {
        let original = try Self.photoWithMakerNotes()
        let before = try Self.properties(original)
        XCTAssertNotNil(before[kCGImagePropertyGPSDictionary], "the fixture must carry GPS, or this passes vacuously")
        XCTAssertNotNil(before[kCGImagePropertyExifDictionary], "the fixture must carry EXIF")
        XCTAssertNotNil(before[kCGImagePropertyTIFFDictionary], "the fixture must carry TIFF")
        XCTAssertNotNil(before[kCGImagePropertyMakerAppleDictionary], "the fixture must carry maker notes")
        let source = OutgoingAttachmentSource(
            content: .data(original), contentType: "image/jpeg", fileName: nil, durationMs: nil, viewOnce: false
        )

        let uploaded = try await sendAndOpen(source, plaintextCount: ImageMetadataStripper.strip(original).data.count)

        let after = try Self.properties(uploaded)
        XCTAssertNil(after[kCGImagePropertyGPSDictionary], "GPS survived the send")
        XCTAssertNil(after[kCGImagePropertyExifDictionary], "EXIF survived the send")
        XCTAssertNil(after[kCGImagePropertyTIFFDictionary], "TIFF (device model, timestamps) survived the send")
        XCTAssertNil(after[kCGImagePropertyMakerAppleDictionary], "maker notes survived the send")
        XCTAssertNil(uploaded.range(of: Data("msgr-fixture".utf8)), "a metadata string is still in the bytes")
    }

    func testTheSentVideoHasNoLocationAtomCreationDateOrMetadataItem() async throws {
        let root = try XCTUnwrap(directory)
        let original = try await StoryMovieFixture.movie(in: root, creationDate: Self.creationDate)
        XCTAssertNotNil(
            original.range(of: Data(StoryMovieFixture.location.utf8)),
            "the fixture must carry its location atom, or this passes vacuously"
        )
        XCTAssertNotNil(original.range(of: Data(Self.creationDate.utf8)), "the fixture must carry its creation date")
        let source = OutgoingAttachmentSource(
            content: .data(original), contentType: "video/quicktime", fileName: nil, durationMs: nil, viewOnce: false
        )

        let uploaded = try await sendAndOpen(source, plaintextCount: original.count)

        XCTAssertNil(uploaded.range(of: Data(StoryMovieFixture.location.utf8)), "the location atom survived")
        XCTAssertNil(uploaded.range(of: Data(Self.creationDate.utf8)), "the creation date survived")
        let copy = root.appendingPathComponent("uploaded.mov", isDirectory: false)
        try uploaded.write(to: copy)
        let asset = AVURLAsset(url: copy)
        let metadata = try await asset.load(.metadata)
        XCTAssertEqual(metadata.count, 0, "metadata items survived: \(metadata.map { $0.identifier?.rawValue ?? "?" })")
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1, "the uploaded clip still plays")
    }
}
