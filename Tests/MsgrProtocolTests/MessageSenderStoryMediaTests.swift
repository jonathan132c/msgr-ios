import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import LibSignalClient
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-23.9-IOS over real parties (LibSignalClient sessions, encrypted stores, stub relays and object store): Rose
/// posts a photo / video story. The upload path strips the photo's GPS / EXIF before sealing (the uploaded ciphertext
/// opens to an image with neither), the object store gets exactly ONE upload, and every recipient's decrypted story
/// document carries the SAME attachment pointer and no text — for My story, a custom list and a group alike.
final class MessageSenderStoryMediaTests: XCTestCase {
    private var directory: URL?
    private let clock = TestClock(Date(timeIntervalSince1970: 1_767_312_000))

    private static var gpsPhoto: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/gps-exif.jpg")
    }

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Rose, a media-capable sender over her stores, and three accepted peers she can reach.
    private struct Scene {
        let rose: MessagingParty
        let sender: MessageSender
        let peers: [MessagingParty]
    }

    private func scene() async throws -> Scene {
        let root = try XCTUnwrap(directory)
        let rose = try MessagingFixture.party("rose", in: root, clock: clock.clock)
        var peers: [MessagingParty] = []
        for name in ["mara", "jonas", "dad"] {
            let peer = try MessagingFixture.party(name, in: root, clock: clock.clock)
            try await MessagingFixture.connect(rose, to: peer, upload: MessagingFixture.publish(peer))
            _ = try rose.conversations.openOrCreateDirectConversation(aci: peer.aci)
            peers.append(peer)
        }
        return Scene(rose: rose, sender: AttachmentFixture.sender(for: rose, root: root), peers: peers)
    }

    private static func photoSource(_ data: Data) -> OutgoingAttachmentSource {
        OutgoingAttachmentSource(
            content: .data(data), contentType: "image/jpeg", fileName: nil, durationMs: nil, viewOnce: false
        )
    }

    /// Bytes that only claim to be a video: enough for the refusals decided before any upload.
    private static func claimedVideo(milliseconds: Int64?) -> OutgoingAttachmentSource {
        OutgoingAttachmentSource(
            content: .data(Data("a short clip".utf8)), contentType: "video/mp4", fileName: nil,
            durationMs: milliseconds, viewOnce: false
        )
    }

    /// An accepted length over bytes that are not a movie, so its metadata cannot be stripped.
    private static let notAMovie = claimedVideo(milliseconds: 1000)

    /// A real movie (no location) the send path can strip and upload.
    private func videoSource(milliseconds: Int64?) async throws -> OutgoingAttachmentSource {
        let movie = try await StoryMovieFixture.movie(in: XCTUnwrap(directory), location: nil)
        return OutgoingAttachmentSource(
            content: .data(movie), contentType: "video/mp4", fileName: nil, durationMs: milliseconds, viewOnce: false
        )
    }

    /// Scripts one upload whose length is `plaintextCount` sealed; returns the attachment id.
    @discardableResult
    private func scriptUpload(_ party: MessagingParty, plaintextCount: Int) -> String {
        let id = UUID().uuidString.lowercased()
        AttachmentFixture.scriptUpload(
            party, id: id, contentLength: AttachmentLimits.sealedSize(plaintextCount: Int64(plaintextCount))
        )
        return id
    }

    /// `recipient`'s story from Rose's last 1:1 batch to it, decrypted by hand through its own identity.
    private func story(from rose: MessagingParty, to recipient: MessagingParty) throws -> ContentDocument.Story {
        let envelope = try MessagingFixture.lastEnvelope(from: rose, to: recipient)
        let padded = try signalDecryptPreKey(
            message: PreKeySignalMessage(bytes: envelope.content),
            from: ProtocolAddress(name: rose.aci, deviceId: 1),
            localAddress: ProtocolAddress(name: recipient.aci, deviceId: UInt32(recipient.deviceId)),
            sessionStore: recipient.party.store,
            identityStore: recipient.party.store,
            preKeyStore: recipient.party.store,
            signedPreKeyStore: recipient.party.store,
            kyberPreKeyStore: recipient.party.store,
            context: NullContext()
        )
        let document = try ContentDocument.decode(ContentPadding.unpad(padded))
        guard case let .story(story) = document else {
            XCTFail("\(recipient.aci) decrypted \(document), not a story")
            throw MessageSendFailure.invalidStory
        }
        return story
    }

    // MARK: - AC1: the upload path strips location metadata; the document is an attachment and no text

    func testTheUploadedPhotoHasNoLocationMetadataAndTheDocumentCarriesNoText() async throws {
        let scene = try await scene()
        let original = try Data(contentsOf: Self.gpsPhoto)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(original as CFData, nil))
        let before = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertNotNil(before[kCGImagePropertyGPSDictionary], "the fixture must carry GPS, or this passes vacuously")
        let id = try scriptUpload(scene.rose, plaintextCount: ImageMetadataStripper.strip(original).data.count)

        let timestamp = try await scene.sender.sendMediaStory(Self.photoSource(original), caption: "Moving day")

        let put = try XCTUnwrap(scene.rose.server.requests("PUT \(AttachmentFixture.objectPath(id))").first)
        let ciphertext = try XCTUnwrap(put.httpBody)
        let story = try story(from: scene.rose, to: scene.peers[0])
        XCTAssertEqual(story.timestamp, timestamp)
        XCTAssertNil(story.text, "a media story carries no text")
        XCTAssertEqual(story.caption, "Moving day")
        let file = try XCTUnwrap(story.attachment)
        XCTAssertEqual(file.attachmentId, id)
        XCTAssertEqual(file.contentType, "image/jpeg")
        XCTAssertFalse(file.viewOnce)
        XCTAssertEqual(file.digest, Data(SHA256.hash(data: ciphertext)), "the digest names the uploaded ciphertext")

        let uploaded = try AttachmentCipher.open(ciphertext, key: file.key, nonce: file.nonce)
        let image = try XCTUnwrap(CGImageSourceCreateWithData(uploaded as CFData, nil))
        let after = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
        XCTAssertNil(after[kCGImagePropertyGPSDictionary], "the uploaded plaintext kept its GPS")
        XCTAssertNil(after[kCGImagePropertyExifDictionary], "the uploaded plaintext kept its EXIF")
        XCTAssertNil(ciphertext.range(of: original.prefix(64)), "plaintext reached the object store")
    }

    /// A library video carries its QuickTime location; the story send path must upload the movie without it.
    func testTheUploadedVideoHasNoLocationMetadata() async throws {
        let scene = try await scene()
        let root = try XCTUnwrap(directory)
        let original = try await StoryMovieFixture.movie(in: root)
        let marker = Data(StoryMovieFixture.location.utf8)
        XCTAssertNotNil(original.range(of: marker), "the fixture must carry its location, or this passes vacuously")
        let id = scriptUpload(scene.rose, plaintextCount: original.count)
        let source = OutgoingAttachmentSource(
            content: .data(original), contentType: "video/quicktime", fileName: nil, durationMs: 300, viewOnce: false
        )

        try await scene.sender.sendMediaStory(source, caption: nil)

        let put = try XCTUnwrap(scene.rose.server.requests("PUT \(AttachmentFixture.objectPath(id))").first)
        let file = try XCTUnwrap(story(from: scene.rose, to: scene.peers[0]).attachment)
        let uploaded = try AttachmentCipher.open(XCTUnwrap(put.httpBody), key: file.key, nonce: file.nonce)
        XCTAssertNil(uploaded.range(of: marker), "the uploaded movie kept its location")
        XCTAssertNil(uploaded.range(of: Data("location.ISO6709".utf8)), "the uploaded movie kept a location key")
        XCTAssertEqual(file.contentType, "video/quicktime")
        XCTAssertEqual(file.duration, 300)
        let copy = root.appendingPathComponent("uploaded.mov", isDirectory: false)
        try uploaded.write(to: copy)
        let tracks = try await AVURLAsset(url: copy).loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1, "the uploaded movie still plays: its video track is intact")
    }

    func testBytesThatAreNotAMovieAreRefusedBeforeAnyRequest() async throws {
        let scene = try await scene()
        let before = scene.rose.server.requests.count
        do throws(MessageSendFailure) {
            try await scene.sender.sendMediaStory(Self.notAMovie, caption: nil)
            XCTFail("bytes whose metadata could not be stripped were uploaded")
        } catch {
            XCTAssertEqual(error, .attachmentUploadFailed)
        }
        XCTAssertEqual(scene.rose.server.requests.count, before, "a request left for an unstrippable video")
    }

    // MARK: - AC2: one upload, the same pointer to every recipient

    func testAPhotoStoryUploadsOnceAndEveryRecipientGetsTheSamePointer() async throws {
        let scene = try await scene()
        let original = try Data(contentsOf: Self.gpsPhoto)
        let id = try scriptUpload(scene.rose, plaintextCount: ImageMetadataStripper.strip(original).data.count)

        try await scene.sender.sendMediaStory(Self.photoSource(original), caption: nil)

        XCTAssertEqual(scene.rose.server.requests(AttachmentFixture.uploadURLRoute).count, 1, "one upload-url")
        XCTAssertEqual(
            scene.rose.server.requests("PUT \(AttachmentFixture.objectPath(id))").count, 1, "one object PUT"
        )
        var pointers: [ContentDocument.Attachment] = []
        for peer in scene.peers {
            XCTAssertEqual(try scene.rose.batches(to: peer.aci).map { $0.messages.map(\.type) }, [["story"]])
            let story = try story(from: scene.rose, to: peer)
            XCTAssertNil(story.text)
            XCTAssertNil(story.caption)
            try pointers.append(XCTUnwrap(story.attachment))
        }
        XCTAssertEqual(pointers.count, 3)
        XCTAssertEqual(Set(pointers.map(\.attachmentId)), [id], "every recipient names the one upload")
        XCTAssertEqual(Set(pointers.map(\.digest)).count, 1, "the same digest for everyone")
        XCTAssertEqual(Set(pointers.map(\.key)).count, 1, "the same key for everyone")
        XCTAssertEqual(Set(pointers.map(\.nonce)).count, 1, "the same nonce for everyone")
        XCTAssertTrue(pointers.allSatisfy { $0 == pointers[0] }, "the pointers differ")
    }

    func testAListMediaStoryUploadsOnceForItsMembers() async throws {
        let scene = try await scene()
        let lists = StoryListStore(database: scene.rose.database)
        let list = try lists.createList(name: "Close friends", acis: [scene.peers[0].aci, scene.peers[1].aci])
        let video = try await videoSource(milliseconds: 12000)
        let id = scriptUpload(scene.rose, plaintextCount: 0)

        try await scene.sender.sendListMediaStory(video, caption: "Clip", listID: list.id, lists: lists)

        XCTAssertEqual(scene.rose.server.requests(AttachmentFixture.uploadURLRoute).count, 1)
        let first = try XCTUnwrap(story(from: scene.rose, to: scene.peers[0]).attachment)
        let second = try XCTUnwrap(story(from: scene.rose, to: scene.peers[1]).attachment)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.attachmentId, id)
        XCTAssertEqual(first.duration, 12000)
        XCTAssertEqual(first.contentType, "video/mp4")
        XCTAssertTrue(try scene.rose.batches(to: scene.peers[2].aci).isEmpty, "Dad is not on the list")
    }

    // MARK: - Refusals before any request

    func testAVideoOverThirtySecondsIsRefusedBeforeAnyRequest() async throws {
        let scene = try await scene()
        let before = scene.rose.server.requests.count
        for length in [Int64(30001), 31000, nil] {
            do throws(MessageSendFailure) {
                try await scene.sender.sendMediaStory(Self.claimedVideo(milliseconds: length), caption: nil)
                XCTFail("a \(String(describing: length)) ms video was posted")
            } catch {
                XCTAssertEqual(error, .invalidStory)
            }
        }
        XCTAssertEqual(scene.rose.server.requests.count, before, "a request left for a refused video")
    }

    func testAThirtySecondVideoIsPosted() async throws {
        let scene = try await scene()
        let video = try await videoSource(milliseconds: 30000)
        scriptUpload(scene.rose, plaintextCount: 0)

        try await scene.sender.sendMediaStory(video, caption: nil)

        XCTAssertEqual(try story(from: scene.rose, to: scene.peers[0]).attachment?.duration, 30000)
    }

    func testACaptionOverTwoHundredCharactersIsRefusedBeforeAnyRequest() async throws {
        let scene = try await scene()
        let before = scene.rose.server.requests.count
        do throws(MessageSendFailure) {
            try await scene.sender.sendMediaStory(
                Self.claimedVideo(milliseconds: 1000), caption: String(repeating: "a", count: 201)
            )
            XCTFail("a 201-character caption was posted")
        } catch {
            XCTAssertEqual(error, .invalidStory)
        }
        XCTAssertEqual(scene.rose.server.requests.count, before)
    }

    func testAnUnknownListUploadsNothing() async throws {
        let scene = try await scene()
        let before = scene.rose.server.requests.count
        do throws(MessageSendFailure) {
            try await scene.sender.sendListMediaStory(
                Self.claimedVideo(milliseconds: 1000), caption: nil, listID: "missing",
                lists: StoryListStore(database: scene.rose.database)
            )
            XCTFail("a story went to an unknown list")
        } catch {
            XCTAssertEqual(error, .conversationNotFound)
        }
        XCTAssertEqual(scene.rose.server.requests.count, before, "an upload left for an unknown list")
    }

    // MARK: - A group

    func testAGroupMediaStoryIsOneUploadAndOneGroupBatchOfStoryItems() async throws {
        let root = try XCTUnwrap(directory)
        let group = try await GroupScenario.make(in: root)
        let alice = group.alice.party
        let sender = MessageSender(
            store: alice.party.store,
            messages: alice.messages,
            client: alice.server.client,
            clock: PreKeyClock { Date(timeIntervalSince1970: TimeInterval(StoryFixture.now) / 1000) },
            transport: URLSessionAttachmentTransport(session: alice.server.session),
            attachmentStore: AttachmentFixture.store(for: alice, root: root)
        )
        let video = try await videoSource(milliseconds: 5000)
        let id = scriptUpload(alice, plaintextCount: 0)
        let batchesBefore = alice.server.requests(group.putGroupMessages).count

        try await sender.sendGroupMediaStory(video, caption: nil, groupID: group.id, groups: group.alice.groups)

        XCTAssertEqual(alice.server.requests(AttachmentFixture.uploadURLRoute).count, 1)
        XCTAssertEqual(alice.server.requests("PUT \(AttachmentFixture.objectPath(id))").count, 1)
        XCTAssertEqual(alice.server.requests(group.putGroupMessages).count, batchesBefore + 1)
        XCTAssertEqual(try group.lastBatch().messages.map(\.type), ["story", "story"])
    }
}
