import Foundation
import ImageIO
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-5.15-IOS AC1: a GIF picked in the attachment send flow leaves the device only as ciphertext — no request body
/// the relay or the object store sees carries the GIF magic (`GIF87a` / `GIF89a`) or the string `image/gif` — while
/// the Signal-encrypted content document still names `image/gif` and its key opens bytes that are still an animated
/// GIF (the send path no longer flattens a GIF to a JPEG).
final class AttachmentGIFSendTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The committed two-frame GIF (Tests/Fixtures/animated.gif): 1x1, 10 / 20 cs delays, loops 3 times, and a
    /// comment extension the sanitizer must drop.
    static var animatedGIF: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/animated.gif")
    }

    private static let magics = [Data("GIF87a".utf8), Data("GIF89a".utf8)]
    private static let gifType = Data("image/gif".utf8)

    func testAGIFIsUploadedAsCiphertextWithItsTypeOnlyInsideTheEnvelope() async throws {
        let root = try XCTUnwrap(directory)
        let alice = try MessagingFixture.party("alice", in: root)
        let bob = try MessagingFixture.party("bob", in: root)
        try await MessagingFixture.connect(alice, to: bob, upload: MessagingFixture.publish(bob))
        bob.server.on(bob.putMessages(to: alice.aci), ProtocolFixture.accepted)
        _ = try bob.conversations.openOrCreateDirectConversation(aci: alice.aci)

        let gif = try Data(contentsOf: Self.animatedGIF)
        XCTAssertTrue(gif.starts(with: Data("GIF89a".utf8)), "the fixture is not a GIF89a")
        let id = UUID().uuidString.lowercased()
        let path = AttachmentFixture.objectPath(id)
        let url = "https://\(alice.server.host)\(path)"
        let minted = #"{"attachmentId":"\#(id)","uploadUrl":"\#(url)","uploadHeaders":{}}"#
        alice.server.on(AttachmentFixture.uploadURLRoute, .json(200, minted))
        alice.server.on("PUT \(path)", RouteResponse(status: 200, body: Data()))

        try await AttachmentFixture.sender(for: alice, root: root).sendAttachment(
            conversationID: alice.conversations.openOrCreateDirectConversation(aci: bob.aci),
            source: OutgoingAttachmentSource(
                content: .data(gif),
                contentType: "image/gif",
                fileName: "party.gif",
                durationMs: nil,
                viewOnce: false
            )
        )

        // Every body the relay or the object store received: the upload-url request, the ciphertext PUT and the
        // message PUT. None names the type or carries the magic.
        let put = try XCTUnwrap(alice.server.requests("PUT \(path)").first?.httpBody)
        let bodies = alice.server.requests.compactMap(\.httpBody)
        XCTAssertGreaterThanOrEqual(bodies.count, 3, "the upload-url, object and message bodies were not captured")
        for body in bodies {
            for magic in Self.magics {
                XCTAssertNil(body.range(of: magic), "a request body carried the plaintext GIF magic")
            }
            XCTAssertNil(body.range(of: Self.gifType), "a request body named image/gif outside the envelope")
        }
        for header in alice.server.requests.flatMap({ ($0.allHTTPHeaderFields ?? [:]).values }) {
            XCTAssertFalse(header.lowercased().contains("gif"), "a request header disclosed the GIF type")
        }

        // Inside the envelope: image/gif, a .gif name, and a key that opens an animated GIF.
        let outcome = try await bob.processor.process(MessagingFixture.lastEnvelope(from: alice, to: bob))
        guard case let .storedAttachment(bobMessageID, _) = outcome else { return XCTFail("unexpected \(outcome)") }
        let received = try XCTUnwrap(bob.messages.attachments(messageID: bobMessageID).first)
        XCTAssertEqual(received.contentType, "image/gif", "the GIF was flattened to another type")
        XCTAssertEqual(received.fileName, "party.gif")
        let plaintext = try AttachmentCipher.open(
            put,
            key: XCTUnwrap(received.transportKey),
            nonce: XCTUnwrap(received.transportNonce)
        )
        XCTAssertTrue(GIFSanitizer.isGIF(plaintext), "the decrypted attachment is no longer a GIF")
        let decoded = try XCTUnwrap(CGImageSourceCreateWithData(plaintext as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(decoded), 2, "the animation lost a frame on the way")
        XCTAssertEqual(received.size, Int64(plaintext.count))
    }
}
