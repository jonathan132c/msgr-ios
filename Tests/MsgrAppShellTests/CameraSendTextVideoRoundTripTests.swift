import AVFoundation
import CoreText
import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrCameraFeature
import MsgrDesign
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-31.18-IOS AC2, end to end over the production pieces: Rose adds "HELLO" to a clip in the review
/// (`CameraSendModel`), picks Mara and sends through the shell's seams (`makeCameraSendSeams` → the ONE
/// `sendCaptureToMany` pipeline: the burned clip's metadata stripped, then sealed) over the stubbed relay. Mara's
/// production processor stores the pointer and the uploaded ciphertext is opened with ITS key — then separate stages,
/// so each failure names itself: the upload happened; it decrypts (a decrypt failure is never a content mismatch); what
/// decrypts is a movie whose frames carry the burned text, with no metadata (the fixture carries a location, so this
/// cannot pass vacuously); and the capture directory is empty afterwards.
@MainActor
final class CameraSendTextVideoRoundTripTests: XCTestCase {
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

    func testAClipWithTextIsSentBurnedInWithNoMetadata() async throws {
        let rose = try StoryViewerShell { _ in }
        defer { rose.remove() }
        let mara = try ShellFixture()
        defer { mara.remove() }
        let maraStore = MsgrSignalProtocolStore(database: mara.database, keychain: mara.keychain)
        try await CameraSendRoundTrip.serveKeys(of: mara, store: maraStore, on: rose.fixture.server)
        let clip = try await CameraClipFixture.clip(in: rose.fixture.directory)
        XCTAssertNotNil(
            clip.range(of: Data(CameraClipFixture.location.utf8)), "the fixture carries no location: this is vacuous"
        )
        let captures = CameraCaptureStore(base: rose.fixture.directory.appendingPathComponent("camera"))

        let objectID = try await send(clip, from: rose, to: mara, captures: captures)

        // (1) Transport: exactly one upload carried a body (reading it back is the download stage).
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

        // (3) Content: a movie whose frame carries the text where it was placed, and no metadata.
        let movie = rose.fixture.directory.appendingPathComponent("received-\(UUID().uuidString).mov")
        try sent.write(to: movie)
        let frame = try await CameraClipFixture.firstFrame(of: movie)
        let ink = Int(CameraClipFixture.shade) + 100
        let textBox = CGRect(x: 40, y: 90, width: 240, height: 60)
        let control = CGRect(x: 0, y: 0, width: 320, height: 60)
        XCTAssertGreaterThan(
            CameraClipFixture.brightPixels(in: frame, region: textBox, above: ink), 200, "the sent clip has no text"
        )
        XCTAssertEqual(CameraClipFixture.brightPixels(in: frame, region: control, above: ink), 0, "ink elsewhere")
        let asset = AVURLAsset(url: movie)
        let metadata = try await asset.load(.metadata)
        XCTAssertEqual(metadata.count, 0, "the sent clip carries metadata: \(metadata.map(\.identifier))")
        XCTAssertNil(sent.range(of: Data("+37.3349-122.0090".utf8)), "the location survived the burned send")
        XCTAssertNil(sent.range(of: Data("com.apple.quicktime.creationdate".utf8)), "a creation date was sent")

        // (4) Nothing is left in the capture directory: the burned clip and the capture were both deleted.
        let left = (try? FileManager.default.contentsOfDirectory(atPath: captures.directory.path)) ?? []
        XCTAssertEqual(left, [], "the send left files in the capture directory")
    }

    /// Rose's production review: a clip, "HELLO" placed and pinched to 2×, Mara picked, Send. Returns the object id.
    private func send(
        _ clip: Data, from rose: StoryViewerShell, to mara: ShellFixture, captures: CameraCaptureStore
    ) async throws -> String {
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
        let review = try CameraSendModel(
            destination: .chatList,
            capture: captures.write(clip, kind: .video), seams: seams, store: captures,
            onBack: {}, onClose: {}, onSend: {}
        )
        await review.start()
        try review.toggle(XCTUnwrap(review.recipients.first { $0.id == chat }))
        XCTAssertEqual(review.availableTools, [.addText])
        review.toggleTool(.addText)
        review.textDraft = "HELLO"
        review.commitText()
        let id = try XCTUnwrap(review.editList.texts.first?.id, "the text was not placed")
        review.scaleText(id: id, to: 2)
        review.send()
        await review.sendTask?.value
        return objectID
    }
}
