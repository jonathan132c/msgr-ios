import CoreGraphics
import Foundation
import ImageIO
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrCameraFeature
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-31.17-IOS AC2, end to end over the production pieces: Rose draws one ink-purple stroke across a photo in the
/// review (`CameraSendModel`'s Draw), picks Mara and sends through the shell's seams (`makeCameraSendSeams` → the ONE
/// `sendCaptureToMany` pipeline: metadata stripped, then sealed) over the stubbed relay. Mara's production processor
/// stores the pointer, and the uploaded ciphertext is opened with ITS key — then three separate stages, so each failure
/// names itself: the upload happened; it decrypts (a decrypt failure is never a content mismatch); and what decrypts is
/// exactly the flattened picture through the same stripper, the stroke IN its pixels, with no GPS, EXIF or TIFF.
@MainActor
final class CameraSendDrawRoundTripTests: XCTestCase {
    /// The 120 × 80 photo shown one point per pixel, so the stroke's view points are its pixels.
    private static let fitted = CGRect(x: 0, y: 0, width: 120, height: 80)
    private static let pixels = CGSize(width: 120, height: 80)

    func testADrawnPhotoIsSentAsTheFlattenedPictureWithTheStrokeAndNoMetadata() async throws {
        let rose = try StoryViewerShell { _ in }
        defer { rose.remove() }
        let mara = try ShellFixture()
        defer { mara.remove() }
        let maraStore = MsgrSignalProtocolStore(database: mara.database, keychain: mara.keychain)
        try await CameraSendRoundTrip.serveKeys(of: mara, store: maraStore, on: rose.fixture.server)
        let photo = try CameraEditPhotoFixture.photoWithMetadata()

        let (objectID, edits) = try await send(photo, from: rose, to: mara)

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

        // (3) Content: the flatten of the review's list through the pipeline's own stripper, the stroke in it.
        XCTAssertEqual(edits.strokes.count, 1, "the review's edit list does not hold the drawn stroke")
        let flattened = try CameraEditFlattener.flatten(photo, edits: edits)
        XCTAssertEqual(sent, try ImageMetadataStripper.strip(flattened).data, "the sent photo is not the flatten")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(sent as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 120)
        XCTAssertEqual(image.height, 80)
        for x in [30, 90] {
            let pixel = CameraEditPhotoFixture.pixel(of: image, x: x, y: 20)
            XCTAssertTrue(Self.isInkPurple(pixel), "the sent photo has no purple stroke at (\(x), 20): \(pixel)")
        }
        XCTAssertEqual(
            try CameraEditPhotoFixture.corners(of: image), ["red", "green", "yellow", "blue"],
            "the picture off the stroke changed"
        )
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary], "GPS survived the drawn send")
        XCTAssertNil(properties[kCGImagePropertyExifDictionary], "EXIF survived the drawn send")
        XCTAssertNil(properties[kCGImagePropertyTIFFDictionary], "TIFF survived the drawn send")
    }

    /// `--ink-purple` (#D8B4F5) within JPEG tolerance — no quadrant colour comes close.
    private static func isInkPurple(_ rgb: [Int]) -> Bool {
        abs(rgb[0] - 216) < 40 && abs(rgb[1] - 180) < 40 && abs(rgb[2] - 245) < 40
    }

    /// Rose's production review: Draw, ink-purple thick pen, one stroke across the top half, Mara picked, Send. Returns
    /// the uploaded object's id and the edit list the review sent.
    private func send(
        _ photo: Data, from rose: StoryViewerShell, to mara: ShellFixture
    ) async throws -> (String, CameraEditList) {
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
        review.toggleTool(.draw)
        review.setPenColor(.inkPurple)
        review.setPenWidth(.thick)
        for x in stride(from: 10, through: 110, by: 20) {
            review.continueStroke(at: CGPoint(x: x, y: 20), fitted: Self.fitted, pixelSize: Self.pixels)
        }
        review.endStroke(fitted: Self.fitted, pixelSize: Self.pixels)
        let edits = review.editList
        review.send()
        await review.sendTask?.value
        return (objectID, edits)
    }
}
