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
/// channels are where any would surface. MSGR-31.6-IOS AC3 runs both HD captures the same way: the original-size photo
/// and the HD clip (re-muxed passthrough at its recorded size, a separate code path).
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
        try await assertCaptionedPhotoSendLogsNothing(hd: false)
    }

    /// MSGR-31.6-IOS AC3: an HD send (the original resolution, same pipeline) logs none of it either.
    func testAnHDCaptionedSendToTwoChatsLogsNoImageCaptionOrRecipient() async throws {
        try await assertCaptionedPhotoSendLogsNothing(hd: true)
    }

    /// MSGR-31.6-IOS AC3: an HD clip (1920 x 1080, re-muxed passthrough, location and creation date dropped) sent with
    /// a caption to two chats and My story logs none of its bytes, its metadata, the caption or a recipient.
    func testAnHDCaptionedClipSendToTwoChatsLogsNoCaptionOrRecipient() async throws {
        let root = try XCTUnwrap(directory)
        let creationDate = "2026-11-02T09:41:00+0100"
        let original = try await StoryMovieFixture.movie(
            in: root, creationDate: creationDate, width: 1920, height: 1080
        )
        XCTAssertNotNil(
            original.range(of: Data(StoryMovieFixture.location.utf8)),
            "the fixture must carry its location atom, or its marker proves nothing"
        )
        let scene = try await twoChats(in: root)
        let markers = scene.markers + Self.byteMarkers(original) + [StoryMovieFixture.location, creationDate, caption]
        AttachmentFixture.scriptUpload(
            scene.rose, id: UUID().uuidString.lowercased(),
            contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(original.count))
        )
        let source = OutgoingAttachmentSource(
            content: .data(original), contentType: "video/quicktime", fileName: nil, durationMs: nil, viewOnce: false
        )
        try await assertSendLogsNothing(source, scene: scene, root: root, hd: true, markers: markers)
    }

    private func assertCaptionedPhotoSendLogsNothing(hd: Bool) async throws {
        let root = try XCTUnwrap(directory)
        let scene = try await twoChats(in: root)
        // HD: a photo above the standard 2048 px, so the HD path (original size kept) is the one exercised.
        let photo = try AttachmentFixture.photo(side: hd ? 2200 : 64)
        let stripped = try ImageMetadataStripper.strip(
            photo, maxPixel: hd ? .max : AttachmentLimits.maxImagePixel
        ).data
        let markers = scene.markers + Self.byteMarkers(photo) + Self.byteMarkers(stripped) + [caption]
        AttachmentFixture.scriptUpload(
            scene.rose, id: UUID().uuidString.lowercased(),
            contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(stripped.count))
        )
        let source = OutgoingAttachmentSource(
            content: .data(photo), contentType: "image/jpeg", fileName: nil, durationMs: nil, viewOnce: false
        )
        try await assertSendLogsNothing(source, scene: scene, root: root, hd: hd, markers: markers)
    }

    /// Rose and her two accepted chats (Mara, Dad); `markers` holds each peer's aci and each chat's id.
    private struct TwoChats {
        let rose: MessagingParty
        let chats: [String]
        let markers: [String]
    }

    private func twoChats(in root: URL) async throws -> TwoChats {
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
        return TwoChats(rose: rose, chats: chats, markers: markers)
    }

    /// A 24-byte window of `bytes`, as base64 and as hex.
    private static func byteMarkers(_ bytes: Data) -> [String] {
        let window = bytes.dropFirst(32).prefix(24)
        return [Data(window).base64EncodedString(), window.map { String(format: "%02x", $0) }.joined()]
    }

    /// Sends `source` with the caption to both chats and My story under `ProcessLogCapture`, then asserts the path ran
    /// and no captured line carries a marker.
    private func assertSendLogsNothing(
        _ source: OutgoingAttachmentSource, scene: TwoChats, root: URL, hd: Bool, markers: [String]
    ) async throws {
        let sender = AttachmentFixture.sender(for: scene.rose, root: root)
        let capture = try ProcessLogCapture()
        let outcome = try await sender.sendCaptureToMany(
            source, caption: caption, conversationIDs: scene.chats, myStory: true, hd: hd, groups: nil
        )
        let captured = try await capture.finish()

        // The path ran: both chats were sent and the story posted.
        XCTAssertEqual(outcome.failedConversationIDs, [])
        XCTAssertEqual(Set(outcome.messageIDs.keys), Set(scene.chats))
        XCTAssertFalse(outcome.storyFailed)
        for marker in markers {
            XCTAssertFalse(
                captured.all.contains(marker),
                "a captured log carries media bytes, metadata, the caption or a recipient (\(marker.prefix(12))…)"
            )
        }
    }
}
