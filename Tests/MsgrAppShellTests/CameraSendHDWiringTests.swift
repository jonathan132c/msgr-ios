import CoreGraphics
import Foundation
import ImageIO
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrCameraFeature
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-31.6-IOS, pinned on the SIGNAL, not just the handler: over the camera review's PRODUCTION seams
/// (`AppEnvironment.makeCameraSendSeams`), a real encrypted store and the stubbed relay, the cached server HD default
/// actually opens a fresh review with HD on, and the review's `hd` actually reaches the ONE pipeline's sizing — so a
/// forgotten seam fill or a dropped argument fails here instead of quietly sending the standard size forever.
@MainActor
final class CameraSendHDWiringTests: XCTestCase {
    private var authorKeys: ShellFixture?
    private static let mara = StoriesFixture.mara

    override func tearDown() async throws {
        authorKeys?.remove()
    }

    /// One accepted chat with Mara.
    private func shell() throws -> (shell: StoryViewerShell, chat: String) {
        let chat = UUID().uuidString.lowercased()
        let shell = try StoryViewerShell { database in
            try ConversationStore(database: database).insertConversation(
                NewConversation(id: chat, kind: .direct, title: "Mara Okafor", recipientAci: Self.mara)
            )
        }
        return (shell, chat)
    }

    func testTheCachedHDDefaultReachesAFreshReview() throws {
        let (shell, _) = try shell()
        defer { shell.remove() }
        let store = CameraCaptureStore(base: shell.fixture.directory.appendingPathComponent("camera"))
        func review(_ memo: MemoryHDDefaultMemo) throws -> CameraSendModel {
            let seams = shell.environment.makeCameraSendSeams(hdDefaults: memo) { nil }
            return try CameraSendModel(
                destination: .chatList, capture: store.write(UITestCameraFixture.photo), seams: seams, store: store,
                onBack: {}, onClose: {}, onSend: {}
            )
        }

        XCTAssertTrue(try review(MemoryHDDefaultMemo(true)).hd, "a cached true opened the review with HD off")
        XCTAssertFalse(try review(MemoryHDDefaultMemo(false)).hd)
        XCTAssertFalse(try review(MemoryHDDefaultMemo()).hd, "no cached default must start HD off")
    }

    /// The same 2600 × 1950 photo is uploaded at the size of its original-resolution strip with HD on, and of its
    /// 2048 px strip with HD off — one upload per send.
    func testTheReviewsHDReachesTheSendPipeline() async throws {
        let (shell, chat) = try shell()
        defer { shell.remove() }
        try await serveMaraKeys(on: shell)
        let server = shell.fixture.server
        server.on("PUT /v1/messages/\(Self.mara)", RouteResponse(status: 200, body: Data("{}".utf8)))
        let objectID = UUID().uuidString.lowercased()
        let target = try "https://\(XCTUnwrap(server.client.baseURL.host()))/objects/\(objectID)?X-Amz-Signature=a"
        server.on(
            "POST /v1/attachments/upload-url",
            .json(200, #"{"attachmentId":"\#(objectID)","uploadUrl":"\#(target)","uploadHeaders":{}}"#)
        )
        server.on("PUT /objects/\(objectID)", RouteResponse(status: 200, body: Data()))
        let credential = shell.fixture.credential
        let seams = shell.environment.makeCameraSendSeams(
            client: server.client, hdDefaults: MemoryHDDefaultMemo()
        ) { credential }
        let photo = try Self.largePhoto()
        let store = CameraCaptureStore(base: shell.fixture.directory.appendingPathComponent("camera"))

        for hd in [true, false] {
            _ = try await seams.send(
                CameraSendRequest(
                    capture: store.write(photo), caption: nil, conversationIDs: [chat], myStory: false,
                    viewOnce: false, hd: hd
                )
            )
        }

        XCTAssertEqual(server.requests("POST /v1/attachments/upload-url").count, 2, "not one upload per send")
        let uploads = server.requests("PUT /objects/\(objectID)").compactMap(\.httpBody)
        XCTAssertEqual(uploads.count, 2, "an upload carried no body")
        let original = try ImageMetadataStripper.strip(photo, maxPixel: .max).data.count
        let standard = try ImageMetadataStripper.strip(photo).data.count
        XCTAssertNotEqual(original, standard, "the fixture must be above the standard size")
        XCTAssertEqual(
            uploads.first?.count, Int(AttachmentLimits.sealedSize(plaintextCount: Int64(original))),
            "HD on did not upload the original resolution"
        )
        XCTAssertEqual(
            uploads.last?.count, Int(AttachmentLimits.sealedSize(plaintextCount: Int64(standard))),
            "HD off did not upload the standard size"
        )
    }

    /// A 2600 × 1950 JPEG (above the standard 2048 px long edge).
    private static func largePhoto() throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 2600, height: 1950, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.3, green: 0.6, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 2600, height: 1950))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, "public.jpeg" as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// Serves real prekeys as Mara's bundle on `shell`'s relay.
    private func serveMaraKeys(on shell: StoryViewerShell) async throws {
        let keys = try ShellFixture()
        authorKeys = keys
        keys.server.on("PUT /v1/keys", RouteResponse(status: 204, body: Data()))
        let store = MsgrSignalProtocolStore(database: keys.database, keychain: keys.keychain)
        try await PreKeyManager(store: store, client: keys.server.client).generateInitialBatch()
        let upload = try MsgrWire.makeDecoder().decode(
            PreKeyUpload.self, from: XCTUnwrap(keys.server.requests("PUT /v1/keys").last?.httpBody)
        )
        let bundle = PreKeyBundle(identityKey: upload.identityKey, devices: [
            PreKeyBundle.Device(
                deviceId: 1,
                registrationId: 4711,
                signedPreKey: upload.signedPreKey,
                preKey: upload.oneTimePreKeys.first,
                pqPreKey: upload.pqOneTimePreKeys.first ?? upload.pqLastResortPreKey
            ),
        ])
        let body = try MsgrWire.makeEncoder().encode(bundle)
        shell.fixture.server.on("GET /v1/keys/\(Self.mara)/*", RouteResponse(status: 200, body: body))
    }
}
