import CoreGraphics
import Foundation
import ImageIO
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrCameraFeature
@testable import MsgrProtocol
@testable import MsgrStorage
import UniformTypeIdentifiers
import XCTest

/// MSGR-31.16-IOS AC3, end to end over the production pieces: Rose crops a photo to Square and turns it once in the
/// review (`CameraSendModel`), picks Mara and sends through the shell's seams (`makeCameraSendSeams` → the ONE
/// `sendCaptureToMany` pipeline: metadata stripped, then sealed) over the stubbed relay. Mara's production processor
/// stores the pointer, and the uploaded ciphertext is opened with ITS key — then three separate stages, so each failure
/// names itself: the upload happened; it decrypts (a decrypt failure is never a content mismatch); and what decrypts is
/// exactly the flattened picture, run through the same stripper (square, its quadrants one corner clockwise) with no
/// GPS, EXIF or TIFF metadata.
@MainActor
final class CameraSendEditRoundTripTests: XCTestCase {
    private static let edits = CameraEditList(quarterTurns: 1, crop: .square)

    func testAnEditedPhotoIsSentAsTheFlattenedPictureWithNoMetadata() async throws {
        let rose = try StoryViewerShell { _ in }
        defer { rose.remove() }
        let mara = try ShellFixture()
        defer { mara.remove() }
        let maraStore = MsgrSignalProtocolStore(database: mara.database, keychain: mara.keychain)
        try await CameraSendRoundTrip.serveKeys(of: mara, store: maraStore, on: rose.fixture.server)
        let photo = try Self.photoWithMetadata()

        let objectID = try await send(photo, from: rose, to: mara)

        // (1) Transport: exactly one upload carried a body.
        let ciphertext = try XCTUnwrap(
            rose.fixture.server.requests("PUT /objects/\(objectID)").first?.httpBody, "no upload carried a body"
        )
        XCTAssertFalse(ciphertext.isEmpty, "the upload was empty")
        XCTAssertEqual(rose.fixture.server.requests("POST /v1/attachments/upload-url").count, 1, "not one upload")

        // (2) Decrypt: the pointer Mara received opens it (and only it: a wrong key fails the tag).
        let pointer = try await CameraSendRoundTrip.receivedPointer(from: rose, by: mara, store: maraStore)
        let key = try XCTUnwrap(pointer.transportKey, "the pointer carries no key")
        let nonce = try XCTUnwrap(pointer.transportNonce, "the pointer carries no nonce")
        XCTAssertThrowsError(try AttachmentCipher.open(ciphertext, key: AttachmentCipher.generateKey(), nonce: nonce))
        let sent: Data
        do {
            sent = try AttachmentCipher.open(ciphertext, key: key, nonce: nonce)
        } catch {
            return XCTFail("the uploaded attachment did not decrypt with its pointer's key: \(error)")
        }

        // (3) Content: the flattened picture through the pipeline's own stripper, square and turned, no metadata.
        let flattened = try CameraEditFlattener.flatten(photo, edits: Self.edits)
        XCTAssertEqual(sent, try ImageMetadataStripper.strip(flattened).data, "the sent photo is not the flatten")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(sent as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 80)
        XCTAssertEqual(image.height, 80, "the sent photo is not square")
        XCTAssertEqual(try Self.corners(of: image), ["blue", "red", "green", "yellow"], "the sent photo is not turned")
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary], "GPS survived the edited send")
        XCTAssertNil(properties[kCGImagePropertyExifDictionary], "EXIF survived the edited send")
        XCTAssertNil(properties[kCGImagePropertyTIFFDictionary], "TIFF survived the edited send")
    }

    /// Rose's production review: Square, one turn, Mara picked, Send. Returns the uploaded object's id.
    private func send(_ photo: Data, from rose: StoryViewerShell, to mara: ShellFixture) async throws -> String {
        let server = rose.fixture.server
        server.on("PUT /v1/messages/\(mara.credential.aci)", RouteResponse(status: 200, body: Data("{}".utf8)))
        let chat = UUID().uuidString.lowercased()
        try ConversationStore(database: rose.fixture.database).insertConversation(
            NewConversation(id: chat, kind: .direct, title: "Mara Okafor", recipientAci: mara.credential.aci)
        )
        let objectID = UUID().uuidString.lowercased()
        let target = try "https://\(XCTUnwrap(server.client.baseURL.host()))/objects/\(objectID)?X-Amz-Signature=a"
        server.on(
            "POST /v1/attachments/upload-url",
            .json(200, #"{"attachmentId":"\#(objectID)","uploadUrl":"\#(target)","uploadHeaders":{}}"#)
        )
        server.on("PUT /objects/\(objectID)", RouteResponse(status: 200, body: Data()))
        let credential = rose.fixture.credential
        let seams = rose.environment.makeCameraSendSeams(
            client: server.client, hdDefaults: MemoryHDDefaultMemo()
        ) { credential }
        let captures = CameraCaptureStore(base: rose.fixture.directory.appendingPathComponent("camera"))
        let review = try CameraSendModel(
            destination: .chatList, capture: captures.write(photo), seams: seams, store: captures,
            onBack: {}, onClose: {}, onSend: {}
        )
        await review.start()
        try review.toggle(XCTUnwrap(review.recipients.first { $0.id == chat }))
        review.toggleTool(.cropRotate)
        review.setCrop(.square)
        review.rotate()
        XCTAssertEqual(review.editList, Self.edits)
        review.send()
        await review.sendTask?.value
        return objectID
    }

    /// A 120 × 80 JPEG of four solid quadrants (top-left red, top-right green, bottom-left blue, bottom-right yellow)
    /// carrying GPS, EXIF and TIFF metadata, so the no-metadata assertions cannot pass vacuously.
    private static func photoWithMetadata() throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        // CoreGraphics' origin is bottom-left: the top half is y ≥ 40.
        let quadrants: [(CGRect, [CGFloat])] = [
            (CGRect(x: 0, y: 40, width: 60, height: 40), [1, 0, 0]),
            (CGRect(x: 60, y: 40, width: 60, height: 40), [0, 1, 0]),
            (CGRect(x: 0, y: 0, width: 60, height: 40), [0, 0, 1]),
            (CGRect(x: 60, y: 0, width: 60, height: 40), [1, 1, 0]),
        ]
        for (rect, color) in quadrants {
            context.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: 1)
            context.fill(rect)
        }
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 52.5, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Phone"],
        ]
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        )
        try CGImageDestinationAddImage(destination, XCTUnwrap(context.makeImage()), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let data = output as Data
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let before = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertNotNil(before[kCGImagePropertyGPSDictionary], "the fixture must carry GPS, or this passes vacuously")
        XCTAssertNotNil(before[kCGImagePropertyTIFFDictionary], "the fixture must carry TIFF")
        return data
    }

    /// The quadrant colour 4 px inside each corner: top-left, top-right, bottom-right, bottom-left.
    private static func corners(of image: CGImage) throws -> [String] {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let points = [(4, 4), (width - 5, 4), (width - 5, height - 5), (4, height - 5)]
        return points.map { x, y in
            let index = (y * width + x) * 4
            let rgb = [pixels[index], pixels[index + 1], pixels[index + 2]].map { $0 > 128 }
            switch rgb {
            case [true, false, false]: return "red"
            case [false, true, false]: return "green"
            case [false, false, true]: return "blue"
            case [true, true, false]: return "yellow"
            default: return "other"
            }
        }
    }
}
