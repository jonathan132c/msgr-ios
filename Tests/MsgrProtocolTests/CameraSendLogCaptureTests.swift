import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-31.14-IOS AC6, "no analytics event or log line carries image bytes, caption text or a recipient identifier":
/// a capture with a caption goes to two chats and My story through the ONE camera send pipeline (strip, upload,
/// per-chat messages, story post) while `ProcessLogCapture` captures everything the process writes to stdout, stderr
/// and the unified log. The capture proves it can see (its canary is read back on every channel) before the absence of
/// the markers is believed. The app has no analytics sink: nothing on this path could emit an event, and the captured
/// channels are where any would surface.
final class CameraSendLogCaptureTests: XCTestCase {
    private var directory: URL?
    private let caption = "camera-caption-7f3e2a"

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testACaptionedSendToTwoChatsLogsNoImageCaptionOrRecipient() async throws {
        try await assertCaptionedSendLogsNothing(hd: false)
    }

    /// MSGR-31.6-IOS AC3: an HD send (the original resolution, same pipeline) logs none of it either.
    func testAnHDCaptionedSendToTwoChatsLogsNoImageCaptionOrRecipient() async throws {
        try await assertCaptionedSendLogsNothing(hd: true)
    }

    private func assertCaptionedSendLogsNothing(hd: Bool) async throws {
        let root = try XCTUnwrap(directory)
        let rose = try MessagingFixture.party("rose", in: root)
        var markers: [String] = []
        var chats: [String] = []
        for name in ["mara", "dad"] {
            let peer = try MessagingFixture.party(name, in: root)
            try await MessagingFixture.connect(rose, to: peer, upload: MessagingFixture.publish(peer))
            let chat = try rose.conversations.openOrCreateDirectConversation(aci: peer.aci)
            chats.append(chat)
            markers += [peer.aci, chat]
        }
        // HD: a photo above the standard 2048 px, so the HD path (original size kept) is the one exercised.
        let photo = try AttachmentFixture.photo(side: hd ? 2200 : 64)
        let stripped = try ImageMetadataStripper.strip(
            photo, maxPixel: hd ? .max : AttachmentLimits.maxImagePixel
        ).data
        for bytes in [photo, stripped] {
            let window = bytes.dropFirst(32).prefix(24)
            markers += [Data(window).base64EncodedString(), window.map { String(format: "%02x", $0) }.joined()]
        }
        markers.append(caption)
        AttachmentFixture.scriptUpload(
            rose, id: UUID().uuidString.lowercased(),
            contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(stripped.count))
        )
        let sender = AttachmentFixture.sender(for: rose, root: root)
        let source = OutgoingAttachmentSource(
            content: .data(photo), contentType: "image/jpeg", fileName: nil, durationMs: nil, viewOnce: false
        )

        let capture = try ProcessLogCapture()
        let outcome = try await sender.sendCaptureToMany(
            source, caption: caption, conversationIDs: chats, myStory: true, hd: hd, groups: nil
        )
        let captured = try await capture.finish()

        // The path ran: both chats were sent and the story posted.
        XCTAssertEqual(outcome.failedConversationIDs, [])
        XCTAssertEqual(Set(outcome.messageIDs.keys), Set(chats))
        XCTAssertFalse(outcome.storyFailed)
        for marker in markers {
            XCTAssertFalse(
                captured.all.contains(marker),
                "a captured log carries image bytes, the caption or a recipient (\(marker.prefix(12))…)"
            )
        }
    }
}
