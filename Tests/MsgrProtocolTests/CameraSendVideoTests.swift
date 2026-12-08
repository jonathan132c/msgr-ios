import AVFoundation
import Foundation
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-31.14-IOS, clips through the ONE camera send pipeline (`sendCaptureToMany`):
/// - a capture carries no length (the camera never states one), yet My story still posts it: the strip measures the
///   clip and the story leg checks that measured length (it used to refuse every clip as `.invalidStory`);
/// - every clip goes out at the MSGR-5.5-IOS standard video size, fitted within 1280 × 720; a smaller clip keeps its
///   size (passthrough).
final class CameraSendVideoTests: XCTestCase {
    private var directory: URL?

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private struct Scene {
        let rose: MessagingParty
        let sender: MessageSender
        let mara: MessagingParty
        let chat: String
    }

    private func scene() async throws -> Scene {
        let root = try XCTUnwrap(directory)
        let rose = try MessagingFixture.party("rose", in: root)
        let mara = try MessagingFixture.party("mara", in: root)
        try await MessagingFixture.connect(rose, to: mara, upload: MessagingFixture.publish(mara))
        let chat = try rose.conversations.openOrCreateDirectConversation(aci: mara.aci)
        return Scene(rose: rose, sender: AttachmentFixture.sender(for: rose, root: root), mara: mara, chat: chat)
    }

    /// A camera capture as the shell hands it over: bytes in memory, no file name, NO duration.
    private static func capture(_ movie: Data) -> OutgoingAttachmentSource {
        OutgoingAttachmentSource(
            content: .data(movie), contentType: "video/quicktime", fileName: nil, durationMs: nil, viewOnce: false
        )
    }

    /// Mara's document from Rose's last envelope to her (the first, so a prekey message).
    private func document(from rose: MessagingParty, to mara: MessagingParty) throws -> ContentDocument {
        let envelope = try MessagingFixture.lastEnvelope(from: rose, to: mara)
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: envelope.content),
            from: ProtocolAddress(name: rose.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: mara.aci, deviceId: UInt32(mara.deviceId)),
            sessionStore: mara.party.store,
            identityStore: mara.party.store,
            preKeyStore: mara.party.store,
            signedPreKeyStore: mara.party.store,
            kyberPreKeyStore: mara.party.store,
            context: NullContext()
        )
        return try ContentDocument.decode(ContentPadding.unpad(padded))
    }

    // MARK: - My story posts a clip that carried no length

    func testAClipWithoutALengthPostsToMyStoryWithItsMeasuredLength() async throws {
        let root = try XCTUnwrap(directory)
        let scene = try await scene()
        let movie = try await StoryMovieFixture.movie(in: root, location: nil)
        let id = UUID().uuidString.lowercased()
        AttachmentFixture.scriptUpload(
            scene.rose, id: id, contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(movie.count))
        )

        let outcome = try await scene.sender.sendCaptureToMany(
            Self.capture(movie), caption: "hi", conversationIDs: [], myStory: true, hd: false, groups: nil
        )

        XCTAssertFalse(outcome.storyFailed, "My story refused a clip the camera captured")
        let types = try scene.rose.batches(to: scene.mara.aci).map { $0.messages.map(\.type) }
        XCTAssertEqual(types, [["story"]], "Mara got no story")
        guard case let .story(posted) = try document(from: scene.rose, to: scene.mara) else {
            return XCTFail("Mara's document is not a story")
        }
        XCTAssertEqual(posted.attachment?.attachmentId, id)
        let length = try XCTUnwrap(posted.attachment?.duration, "the story's clip carries no length")
        XCTAssertTrue(length > 0 && StoryRules.isAcceptedVideo(milliseconds: length), "measured \(length) ms")
    }

    // MARK: - The standard video size

    func testAClipAboveTheStandardSizeIsSentFittedWithin1280By720() async throws {
        let root = try XCTUnwrap(directory)
        let scene = try await scene()
        let movie = try await StoryMovieFixture.movie(in: root, location: nil, width: 1920, height: 1080)
        let before = try await Self.videoSize(of: movie, in: root)
        XCTAssertEqual(before, CGSize(width: 1920, height: 1080), "the fixture must be above the standard size")
        let id = UUID().uuidString.lowercased()
        AttachmentFixture.scriptUpload(
            scene.rose, id: id, contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(movie.count))
        )

        try await scene.sender.sendCaptureToMany(
            Self.capture(movie), caption: nil, conversationIDs: [scene.chat], myStory: false, hd: false, groups: nil
        )

        let put = try XCTUnwrap(scene.rose.server.requests("PUT \(AttachmentFixture.objectPath(id))").first)
        guard case let .attachment(_, _, attachments, _, _) = try document(from: scene.rose, to: scene.mara),
              let file = attachments.first
        else { return XCTFail("Mara received no attachment") }
        let uploaded = try AttachmentCipher.open(XCTUnwrap(put.httpBody), key: file.key, nonce: file.nonce)
        let after = try await Self.videoSize(of: uploaded, in: root)
        XCTAssertLessThanOrEqual(after.width, CGFloat(AttachmentLimits.maxVideoLongEdge), "sent at \(after)")
        XCTAssertLessThanOrEqual(after.height, CGFloat(AttachmentLimits.maxVideoShortEdge), "sent at \(after)")
        XCTAssertEqual(after.width / after.height, 1920.0 / 1080.0, accuracy: 0.01, "the aspect changed: \(after)")
        XCTAssertNotNil(file.duration, "the chat's pointer carries the clip's length")
    }

    func testTheStripFitsOnlyWhenAskedAndPassesASmallClipThrough() async throws {
        let root = try XCTUnwrap(directory)
        let large = try await StoryMovieFixture.movie(in: root, location: nil, width: 1920, height: 1080)
        let small = try await StoryMovieFixture.movie(in: root, location: nil)

        let fitted = try await Self.strip(large, standardSize: true, in: root)
        let story = try await Self.strip(large, standardSize: false, in: root)
        let kept = try await Self.strip(small, standardSize: true, in: root)

        XCTAssertTrue(fitted.result.downscaled)
        XCTAssertEqual(fitted.size, CGSize(width: 1280, height: 720))
        XCTAssertFalse(story.result.downscaled, "a story (no standard size asked) is still passed through")
        XCTAssertEqual(story.size, CGSize(width: 1920, height: 1080))
        XCTAssertFalse(kept.result.downscaled, "a clip within the standard size is never re-encoded")
        XCTAssertEqual(kept.size, CGSize(width: 64, height: 64))
        XCTAssertEqual(fitted.result.durationMs, story.result.durationMs)
        XCTAssertGreaterThan(kept.result.durationMs, 0)
    }

    /// An over-cap input is refused before the export when the clip would only be passed through; a clip the standard
    /// size downscales is still exported (the re-encode may shrink it below the cap).
    func testAnOverCapPassthroughIsRefusedBeforeItsExport() async throws {
        let root = try XCTUnwrap(directory)
        let small = try await StoryMovieFixture.movie(in: root, location: nil)
        let large = try await StoryMovieFixture.movie(in: root, location: nil, width: 1920, height: 1080)
        let overCap = AttachmentLimits.maxCiphertextBytes + 1
        let input = root.appendingPathComponent("in-\(UUID().uuidString).mov", isDirectory: false)
        let output = root.appendingPathComponent("out-\(UUID().uuidString).mov", isDirectory: false)
        try small.write(to: input)

        do {
            try await VideoMetadataStripper.strip(
                input, contentType: "video/quicktime", to: output, standardSize: true, inputByteCount: overCap
            )
            XCTFail("an over-cap clip within the standard size was exported")
        } catch {
            XCTAssertEqual(error, .tooLarge)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path), "the passthrough was written anyway")

        let largeInput = root.appendingPathComponent("in-\(UUID().uuidString).mov", isDirectory: false)
        let fitted = root.appendingPathComponent("out-\(UUID().uuidString).mov", isDirectory: false)
        try large.write(to: largeInput)
        let result = try await VideoMetadataStripper.strip(
            largeInput, contentType: "video/quicktime", to: fitted, standardSize: true, inputByteCount: overCap
        )
        XCTAssertTrue(result.downscaled, "a clip the standard size re-encodes was refused early")
    }

    func testTheStandardSizeRule() {
        XCTAssertFalse(AttachmentLimits.exceedsStandardVideoSize(width: 1280, height: 720))
        XCTAssertFalse(AttachmentLimits.exceedsStandardVideoSize(width: 720, height: 1280), "portrait fits too")
        XCTAssertTrue(AttachmentLimits.exceedsStandardVideoSize(width: 1281, height: 720))
        XCTAssertTrue(AttachmentLimits.exceedsStandardVideoSize(width: 1080, height: 1920))
        XCTAssertTrue(AttachmentLimits.exceedsStandardVideoSize(width: 1000, height: 1000))
    }

    // MARK: - Helpers

    private static func strip(
        _ movie: Data,
        standardSize: Bool,
        in root: URL
    ) async throws -> (result: VideoMetadataStripper.Stripped, size: CGSize) {
        let input = root.appendingPathComponent("in-\(UUID().uuidString).mov", isDirectory: false)
        let output = root.appendingPathComponent("out-\(UUID().uuidString).mov", isDirectory: false)
        try movie.write(to: input)
        let result = try await VideoMetadataStripper.strip(
            input, contentType: "video/quicktime", to: output, standardSize: standardSize
        )
        return try await (result, videoSize(of: Data(contentsOf: output), in: root))
    }

    /// The first video track's displayed size.
    private static func videoSize(of movie: Data, in root: URL) async throws -> CGSize {
        let url = root.appendingPathComponent("probe-\(UUID().uuidString).mov", isDirectory: false)
        try movie.write(to: url)
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let shown = size.applying(transform)
        return CGSize(width: abs(shown.width), height: abs(shown.height))
    }
}
