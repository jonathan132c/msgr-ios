import CoreGraphics
import Foundation
import ImageIO
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrCameraFeature
@testable import MsgrProtocol
@testable import MsgrStorage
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
        let photo = try CameraEditPhotoFixture.photoWithMetadata()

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
        XCTAssertEqual(
            try CameraEditPhotoFixture.corners(of: image), ["blue", "red", "green", "yellow"],
            "the sent photo is not turned"
        )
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
}
