import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import UniformTypeIdentifiers
import XCTest

/// MSGR-31.6-IOS AC3: an HD capture goes through the ONE camera send pipeline (`sendCaptureToMany(hd: true)`) and
/// reaches the stubbed relay's object store at its ORIGINAL resolution with none of its metadata. Each test opens the
/// uploaded ciphertext with the key and nonce of the pointer the recipient decrypted (a missing upload, a decrypt
/// failure and a content mismatch are separate assertions) and reads the plaintext back: a photo with CGImageSource
/// (4032 × 3024 kept; no GPS, EXIF, TIFF or maker notes), a clip with AVAsset (1920 × 1080 kept; no metadata item, no
/// location atom, no creation date). The fixtures are checked to carry that metadata — and to be larger than the
/// standard size — first, so a bypassed strip or an ignored `hd` goes red. HD off still sends the standard size.
final class CameraSendHDTests: XCTestCase {
    private var directory: URL?

    private static let width = 4032
    private static let height = 3024
    private static let creationDate = "2026-11-02T09:41:00+0100"

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: - Photos

    func testAnHDPhotoIsSentAtItsOriginalResolutionWithNoMetadata() async throws {
        let original = try Self.largePhotoWithMetadata()
        let before = try CameraSendStripTests.properties(original)
        XCTAssertEqual(before[kCGImagePropertyPixelWidth] as? Int, Self.width, "the fixture must exceed 2048 px")
        XCTAssertNotNil(before[kCGImagePropertyGPSDictionary], "the fixture must carry GPS, or this passes vacuously")
        XCTAssertNotNil(before[kCGImagePropertyExifDictionary], "the fixture must carry EXIF")
        XCTAssertNotNil(before[kCGImagePropertyTIFFDictionary], "the fixture must carry TIFF")
        XCTAssertNotNil(before[kCGImagePropertyMakerAppleDictionary], "the fixture must carry maker notes")

        let uploaded = try await sendAndOpen(
            Self.photoSource(original), hd: true,
            plaintextCount: ImageMetadataStripper.strip(original, maxPixel: .max).data.count
        )

        let after = try CameraSendStripTests.properties(uploaded)
        XCTAssertEqual(after[kCGImagePropertyPixelWidth] as? Int, Self.width, "HD did not keep the original width")
        XCTAssertEqual(after[kCGImagePropertyPixelHeight] as? Int, Self.height, "HD did not keep the original height")
        XCTAssertNil(after[kCGImagePropertyGPSDictionary], "GPS survived the HD send")
        XCTAssertNil(after[kCGImagePropertyExifDictionary], "EXIF survived the HD send")
        XCTAssertNil(after[kCGImagePropertyTIFFDictionary], "TIFF (device model, timestamps) survived the HD send")
        XCTAssertNil(after[kCGImagePropertyMakerAppleDictionary], "maker notes survived the HD send")
        XCTAssertNil(uploaded.range(of: Data("msgr-fixture".utf8)), "a metadata string is still in the bytes")
    }

    func testWithHDOffThePhotoIsSentAtTheStandardSize() async throws {
        let original = try Self.largePhotoWithMetadata()

        let uploaded = try await sendAndOpen(
            Self.photoSource(original), hd: false,
            plaintextCount: ImageMetadataStripper.strip(original).data.count
        )

        let after = try CameraSendStripTests.properties(uploaded)
        let width = try XCTUnwrap(after[kCGImagePropertyPixelWidth] as? Int)
        let height = try XCTUnwrap(after[kCGImagePropertyPixelHeight] as? Int)
        XCTAssertEqual(max(width, height), AttachmentLimits.maxImagePixel, "HD off did not send the standard size")
        XCTAssertNil(after[kCGImagePropertyGPSDictionary])
    }

    // MARK: - Video

    func testAnHDClipIsSentAtItsRecordedSizeWithNoLocationOrCreationDate() async throws {
        let root = try XCTUnwrap(directory)
        let original = try await StoryMovieFixture.movie(
            in: root, creationDate: Self.creationDate, width: 1920, height: 1080
        )
        XCTAssertNotNil(
            original.range(of: Data(StoryMovieFixture.location.utf8)),
            "the fixture must carry its location atom, or this passes vacuously"
        )
        XCTAssertNotNil(original.range(of: Data(Self.creationDate.utf8)), "the fixture must carry its creation date")
        let recorded = try await Self.videoSize(of: original, in: root)
        XCTAssertEqual(recorded, CGSize(width: 1920, height: 1080), "the fixture must be above the standard size")

        let uploaded = try await sendAndOpen(
            OutgoingAttachmentSource(
                content: .data(original), contentType: "video/quicktime", fileName: nil, durationMs: nil,
                viewOnce: false
            ),
            hd: true, plaintextCount: original.count
        )

        XCTAssertNil(uploaded.range(of: Data(StoryMovieFixture.location.utf8)), "the location atom survived")
        XCTAssertNil(uploaded.range(of: Data(Self.creationDate.utf8)), "the creation date survived")
        let copy = root.appendingPathComponent("uploaded-hd.mov", isDirectory: false)
        try uploaded.write(to: copy)
        let asset = AVURLAsset(url: copy)
        let metadata = try await asset.load(.metadata)
        XCTAssertEqual(metadata.count, 0, "metadata items survived: \(metadata.map { $0.identifier?.rawValue ?? "?" })")
        for format in try await asset.load(.availableMetadataFormats) {
            let items = try await asset.loadMetadata(for: format)
            XCTAssertEqual(items.count, 0, "\(format.rawValue) metadata survived")
        }
        let sent = try await Self.videoSize(of: uploaded, in: root)
        XCTAssertEqual(sent, CGSize(width: 1920, height: 1080), "HD did not keep the clip's recorded size")
    }

    // MARK: - Helpers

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

    /// Sends `source` to Mara's chat with `hd` and returns the uploaded plaintext, opened with the pointer Mara
    /// decrypted. Exactly one upload goes out.
    private func sendAndOpen(_ source: OutgoingAttachmentSource, hd: Bool, plaintextCount: Int) async throws -> Data {
        let scene = try await scene()
        let id = UUID().uuidString.lowercased()
        AttachmentFixture.scriptUpload(
            scene.rose, id: id, contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(plaintextCount))
        )

        let outcome = try await scene.sender.sendCaptureToMany(
            source, caption: nil, conversationIDs: [scene.chat], myStory: false, hd: hd, groups: nil
        )

        XCTAssertEqual(outcome.failedConversationIDs, [], "the chat's message did not go out")
        let uploads = scene.rose.server.requests(AttachmentFixture.uploadURLRoute)
        XCTAssertEqual(uploads.count, 1, "not exactly one upload")
        // Transport: the ciphertext reached the object store.
        let put = try XCTUnwrap(
            scene.rose.server.requests("PUT \(AttachmentFixture.objectPath(id))").first, "no upload was captured"
        )
        let ciphertext = try XCTUnwrap(put.httpBody, "the upload carried no body")
        let file = try pointer(from: scene.rose, to: scene.mara)
        XCTAssertEqual(file.digest, Data(SHA256.hash(data: ciphertext)), "the pointer names the uploaded ciphertext")
        // Decrypt: the pointer's key opens it (a wrong key fails the AEAD tag — a decrypt failure, not transport).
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

    private static func photoSource(_ data: Data) -> OutgoingAttachmentSource {
        OutgoingAttachmentSource(
            content: .data(data), contentType: "image/jpeg", fileName: nil, durationMs: nil, viewOnce: false
        )
    }

    /// A 4032 × 3024 JPEG (a 12 MP phone photo) carrying the committed fixture's GPS, EXIF and TIFF dictionaries plus
    /// an Apple maker note (`{MakerApple}`), as an iPhone camera writes it.
    static func largePhotoWithMetadata() throws -> Data {
        let fixture = try Data(contentsOf: CameraSendStripTests.gpsPhoto)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(fixture as CFData, nil))
        var properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        properties[kCGImagePropertyMakerAppleDictionary] = ["1": 14, "8": [0.1, 0.2, 0.3]] as [String: Any]
        properties.removeValue(forKey: kCGImagePropertyPixelWidth)
        properties.removeValue(forKey: kCGImagePropertyPixelHeight)
        properties.removeValue(forKey: kCGImagePropertyOrientation)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.9, green: 0.8, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination), "the large fixture could not be written")
        return output as Data
    }

    /// The first video track's displayed size.
    private static func videoSize(of movie: Data, in root: URL) async throws -> CGSize {
        let url = root.appendingPathComponent("probe-\(UUID().uuidString).mov", isDirectory: false)
        try movie.write(to: url)
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let shown = size.applying(transform)
        return CGSize(width: abs(shown.width), height: abs(shown.height))
    }
}
