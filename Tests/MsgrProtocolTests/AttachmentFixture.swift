import CoreGraphics
import Foundation
import ImageIO
import MsgrAPI
@testable import MsgrProtocol
@testable import MsgrStorage
import UniformTypeIdentifiers
import XCTest

/// Shared pieces of the attachment send / receive suites: a sender wired to a party's stub session, the scripted
/// object-store routes, and a deterministic ~1 MiB photo.
enum AttachmentFixture {
    static let uploadURLRoute = "POST /v1/attachments/upload-url"

    /// The object-store path one attachment is PUT to / fetched from on the stub host.
    static func objectPath(_ id: String) -> String {
        "/objects/\(id)"
    }

    /// `party`'s sender, with its transport on the party's stubbed session and an attachment store under `root`.
    static func sender(for party: MessagingParty, root: URL) -> MessageSender {
        MessageSender(
            store: party.party.store,
            messages: party.messages,
            client: party.server.client,
            transport: URLSessionAttachmentTransport(session: party.server.session),
            attachmentStore: store(for: party, root: root)
        )
    }

    /// `party`'s attachment store under `root` (the same directory every call).
    static func store(for party: MessagingParty, root: URL) -> EncryptedAttachmentStore {
        EncryptedAttachmentStore(root: root.appendingPathComponent("attachments-\(party.aci)", isDirectory: true))
    }

    /// Scripts `party`'s server to mint `id` for an upload of `contentLength` bytes and to accept the PUT.
    static func scriptUpload(_ party: MessagingParty, id: String, contentLength: Int64) {
        let body = """
        {"attachmentId":"\(id)","uploadUrl":"https://\(party.server.host)\(objectPath(id))?X-Amz-Signature=abc",\
        "uploadHeaders":{"content-length":"\(contentLength)"}}
        """
        party.server.on(uploadURLRoute, .json(200, body))
        party.server.on("PUT \(objectPath(id))", RouteResponse(status: 200, body: Data()))
    }

    /// Scripts `party`'s server to hand out a download URL for `id` and to serve `ciphertext` there.
    static func scriptDownload(_ party: MessagingParty, id: String, serving response: RouteResponse) {
        party.server.on(
            "GET /v1/attachments/\(id)/download-url",
            .json(200, #"{"downloadUrl":"https://\#(party.server.host)\#(objectPath(id))?X-Amz-Signature=def"}"#)
        )
        party.server.on("GET \(objectPath(id))", response)
    }

    /// A deterministic noisy RGB photo of `side` x `side` (about 1 MiB as JPEG at 600 px), tagged with GPS.
    static func photo(side: Int = 600) throws -> Data {
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        var state: UInt32 = 0x1234_5678
        for index in pixels.indices {
            state = state &* 1_664_525 &+ 1_013_904_223
            pixels[index] = UInt8(truncatingIfNeeded: state >> 24)
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let image = try XCTUnwrap(
            CGImage(
                width: side,
                height: side,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        )
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        )
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 1.0,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 1.5, kCGImagePropertyGPSLatitudeRef: "N"],
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}
