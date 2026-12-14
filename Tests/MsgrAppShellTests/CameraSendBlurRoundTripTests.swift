import CoreGraphics
import CoreText
import Foundation
import ImageIO
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrCameraFeature
import MsgrDesign
@testable import MsgrProtocol
@testable import MsgrStorage
import UniformTypeIdentifiers
import XCTest

/// MSGR-31.8-IOS AC5, end to end over the production pieces: Rose edits the two-face photo in the review — crops it
/// square, draws one stroke, adds "Hi" and blurs its faces through the LIVE on-device detector — picks Mara and sends
/// through the shell's seams (`makeCameraSendSeams` → the ONE `sendCaptureToMany` pipeline: metadata stripped, then
/// sealed) over the stubbed relay. Mara's production processor stores the pointer and the uploaded ciphertext is opened
/// with ITS key — then four separate stages, so each failure names itself: the upload happened; it decrypts (a decrypt
/// failure is never a content mismatch); what decrypts is exactly the flattened picture through the same stripper with
/// all four edits in its pixels; and it carries no GPS, EXIF or TIFF (the input carries all three, so this cannot pass
/// vacuously).
@MainActor
final class CameraSendBlurRoundTripTests: XCTestCase {
    private static let fonts = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/Fonts", isDirectory: true)

    override func setUp() async throws {
        // A second registration in the same process is refused with "already registered"; the lookup decides.
        let face = Self.fonts.appendingPathComponent("BricolageGrotesque-Bold.ttf")
        CTFontManagerRegisterFontsForURL(face as CFURL, .process, nil)
        let font = CTFontCreateWithName(MsgrFont.displayBold as CFString, 12, nil)
        guard CTFontCopyPostScriptName(font) as String == MsgrFont.displayBold else {
            XCTFail("\(MsgrFont.displayBold) is not registered from App/Fonts")
            return
        }
    }

    func testAFourEditPhotoIsSentAsTheFlattenedPictureWithNoMetadata() async throws {
        let rose = try StoryViewerShell { _ in }
        defer { rose.remove() }
        let mara = try ShellFixture()
        defer { mara.remove() }
        let maraStore = MsgrSignalProtocolStore(database: mara.database, keychain: mara.keychain)
        try await CameraSendRoundTrip.serveKeys(of: mara, store: maraStore, on: rose.fixture.server)
        let photo = try Self.twoFacePhotoWithMetadata()

        let sending = try await send(photo, from: rose, to: mara)
        let (objectID, edits, captures) = (sending.objectID, sending.edits, sending.captures)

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

        // (3) Content: the review's list holds all four edits, and the sent bytes are its flatten through the
        // pipeline's own stripper.
        XCTAssertEqual(edits.crop, .square)
        XCTAssertEqual(edits.strokes.count, 1, "the review's edit list does not hold the drawn stroke")
        XCTAssertEqual(edits.texts.count, 1, "the review's edit list does not hold the text")
        XCTAssertEqual(edits.blurs.count, 2, "the live detector did not make two blur areas")
        let flattened = try CameraEditFlattener.flatten(photo, edits: edits)
        XCTAssertEqual(sent, try ImageMetadataStripper.strip(flattened).data, "the sent photo is not the flatten")
        let size = try Self.pixelSize(of: photo)
        let output = edits.outputPixelSize(for: size)
        let image = try Self.decode(sent)
        XCTAssertEqual(CGFloat(image.width), output.width, "the sent photo is not the square crop")
        XCTAssertEqual(CGFloat(image.height), output.height)
        try assertTheStrokeIsInThePixels(image)
        try assertOnlyTheBlurAreasDiffer(sent: sent, edits: edits, photoSize: size)

        // (4) Metadata: none of the input's GPS, EXIF or TIFF survived.
        let source = try XCTUnwrap(CGImageSourceCreateWithData(sent as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary], "GPS survived the four-edit send")
        XCTAssertNil(properties[kCGImagePropertyExifDictionary], "EXIF survived the four-edit send")
        XCTAssertNil(properties[kCGImagePropertyTIFFDictionary], "TIFF survived the four-edit send")

        // A successful send discards the capture: the temporary directory is empty.
        XCTAssertEqual(UITestCameraStoreProbe.fileCount(in: captures.directory), 0, "the capture was not discarded")
    }

    /// `--ink-purple` (#D8B4F5) within JPEG tolerance, on the stroke across the top of the square.
    private func assertTheStrokeIsInThePixels(_ image: CGImage) throws {
        let pixel = CameraEditPhotoFixture.pixel(of: image, x: image.width / 2, y: Int(Double(image.height) * 0.04))
        XCTAssertTrue(
            abs(pixel[0] - 216) < 40 && abs(pixel[1] - 180) < 40 && abs(pixel[2] - 245) < 40,
            "the sent photo has no purple stroke across its top: \(pixel)"
        )
    }

    /// Against the same list WITHOUT its blur areas: inside each area (mapped through the crop) the picture differs,
    /// and everywhere clear of them it matches within the JPEG encoder's tolerance.
    private func assertOnlyTheBlurAreasDiffer(sent: Data, edits: CameraEditList, photoSize: CGSize) throws {
        var plain = edits
        plain.blurs = []
        let photo = try Self.twoFacePhotoWithMetadata()
        let flattened = try CameraEditFlattener.flatten(photo, edits: plain)
        let unblurred = try Self.decode(ImageMetadataStripper.strip(flattened).data)
        let blurred = try Self.decode(sent)
        XCTAssertEqual(blurred.width, unblurred.width)
        let crop = edits.resolvedCropRect(for: photoSize)
        let bounds = CGRect(x: 0, y: 0, width: crop.width, height: crop.height)
        let areas = edits.resolvedBlurPixelRects(for: photoSize).map {
            $0.offsetBy(dx: -crop.minX, dy: -crop.minY).intersection(bounds)
        }.filter { !$0.isNull && !$0.isEmpty }
        XCTAssertFalse(areas.isEmpty, "no blur area falls inside the square crop")
        let first = Self.pixels(unblurred)
        let second = Self.pixels(blurred)
        for area in areas {
            let mean = Self.meanDifference(first, second, width: blurred.width, in: area)
            XCTAssertGreaterThanOrEqual(mean, 3, "an area was not blurred in the sent photo")
        }
        var sum = 0
        var count = 0
        let clear = areas.map { $0.insetBy(dx: -16, dy: -16) }
        for y in 0 ..< blurred.height {
            for x in 0 ..< blurred.width where !clear.contains(where: { $0.contains(CGPoint(x: x, y: y)) }) {
                let index = (y * blurred.width + x) * 4
                sum += (0 ..< 3).map { abs(Int(first[index + $0]) - Int(second[index + $0])) }.reduce(0, +)
                count += 3
            }
        }
        XCTAssertGreaterThan(count, 0)
        XCTAssertLessThanOrEqual(Double(sum) / Double(count), 1.5, "pixels outside the blur areas changed")
    }

    // MARK: Sending

    /// What the review sent: the uploaded object's id, its edit list and the capture store.
    private struct Sent {
        let objectID: String
        let edits: CameraEditList
        let captures: CameraCaptureStore
    }

    /// Rose's production review: crop square, one stroke across the top, "Hi", Blur faces (the live detector), Mara
    /// picked, Send. Returns the uploaded object's id, the edit list the review sent and the capture store.
    private func send(
        _ photo: Data, from rose: StoryViewerShell, to mara: ShellFixture
    ) async throws -> Sent {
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
        // The review shows the square crop at one point per pixel.
        let size = try Self.pixelSize(of: photo)
        let side = min(size.width, size.height)
        let fitted = CGRect(x: 0, y: 0, width: side, height: side)
        review.setCrop(.square)
        review.toggleTool(.draw)
        review.setPenColor(.inkPurple)
        review.setPenWidth(.thick)
        for x in stride(from: 0.1, through: 0.9, by: 0.2) {
            review.continueStroke(at: CGPoint(x: side * x, y: side * 0.04), fitted: fitted, pixelSize: size)
        }
        review.endStroke(fitted: fitted, pixelSize: size)
        review.toggleTool(.addText)
        review.textDraft = "Hi"
        review.commitText()
        review.toggleTool(.blurFaces)
        await review.detectionTask?.value
        XCTAssertEqual(review.faceDetection, .finished(count: 2), "the on-device detector did not find the two faces")
        let edits = review.editList
        review.send()
        await review.sendTask?.value
        return Sent(objectID: objectID, edits: edits, captures: captures)
    }

    // MARK: Fixture

    /// The committed two-face photo re-encoded with GPS, EXIF and TIFF dictionaries, the way a phone writes it.
    private static func twoFacePhotoWithMetadata() throws -> Data {
        let image = try decode(AppShellTwoFaceFixture.data())
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 52.5, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Phone"],
        ]
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(output as CFData, nil))
        let written = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertNotNil(written[kCGImagePropertyGPSDictionary], "the input must carry GPS, or this passes vacuously")
        XCTAssertNotNil(written[kCGImagePropertyTIFFDictionary], "the input must carry TIFF")
        return output as Data
    }

    private static func decode(_ data: Data) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private static func pixelSize(of data: Data) throws -> CGSize {
        let image = try decode(data)
        return CGSize(width: image.width, height: image.height)
    }

    private static func pixels(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    private static func meanDifference(_ first: [UInt8], _ second: [UInt8], width: Int, in region: CGRect) -> Double {
        var sum = 0
        var count = 0
        for y in Int(region.minY) ..< Int(region.maxY) {
            for x in Int(region.minX) ..< Int(region.maxX) {
                let index = (y * width + x) * 4
                sum += (0 ..< 3).map { abs(Int(first[index + $0]) - Int(second[index + $0])) }.reduce(0, +)
                count += 3
            }
        }
        return Double(sum) / Double(max(count, 1))
    }
}
