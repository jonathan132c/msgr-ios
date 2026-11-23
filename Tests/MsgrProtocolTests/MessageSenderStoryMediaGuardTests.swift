import Foundation
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-11.178-IOS over real parties (encrypted stores, stub relay and object store): the story media send path fails
/// fast and uploads nothing for nobody. A video whose INPUT is already over the cap is `.attachmentTooLarge` before it
/// is re-muxed, and an empty My story or custom-list audience neither strips, seals, uploads nor posts — every one of
/// those steps would be a request to the fixture's server, so an unchanged request count proves none ran.
final class MessageSenderStoryMediaGuardTests: XCTestCase {
    private var directory: URL?
    private let clock = TestClock(Date(timeIntervalSince1970: 1_767_312_000))

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Rose and her media-capable sender; `peers` accepted peers she can reach (none for an empty audience).
    private func rose(peers names: [String]) async throws -> (MessagingParty, MessageSender) {
        let root = try XCTUnwrap(directory)
        let rose = try MessagingFixture.party("rose", in: root, clock: clock.clock)
        for name in names {
            let peer = try MessagingFixture.party(name, in: root, clock: clock.clock)
            try await MessagingFixture.connect(rose, to: peer, upload: MessagingFixture.publish(peer))
            _ = try rose.conversations.openOrCreateDirectConversation(aci: peer.aci)
        }
        return (rose, AttachmentFixture.sender(for: rose, root: root))
    }

    /// A real, strippable movie: without the guard it would be re-muxed and uploaded.
    private func video() async throws -> OutgoingAttachmentSource {
        let movie = try await StoryMovieFixture.movie(in: XCTUnwrap(directory), location: nil)
        return OutgoingAttachmentSource(
            content: .data(movie), contentType: "video/mp4", fileName: nil, durationMs: 5000, viewOnce: false
        )
    }

    /// The input is a sparse file just over the cap, and not a movie: a strip that ran first would answer
    /// `.attachmentUploadFailed`, so `.attachmentTooLarge` proves the size was checked before the re-mux.
    func testAVideoLargerThanTheCapIsRefusedBeforeAnyRemux() async throws {
        let (rose, sender) = try await rose(peers: ["mara"])
        let large = try XCTUnwrap(directory).appendingPathComponent("large.mp4", isDirectory: false)
        XCTAssertTrue(FileManager.default.createFile(atPath: large.path, contents: nil))
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(AttachmentLimits.maxCiphertextBytes) + 1)
        try handle.close()
        let source = OutgoingAttachmentSource(
            content: .file(large), contentType: "video/mp4", fileName: nil, durationMs: 1000, viewOnce: false
        )
        let before = rose.server.requests.count
        do throws(MessageSendFailure) {
            try await sender.sendMediaStory(source, caption: nil)
            XCTFail("a video over the cap was posted")
        } catch {
            XCTAssertEqual(error, .attachmentTooLarge, "the size cap was not checked before the re-mux")
        }
        XCTAssertEqual(rose.server.requests.count, before, "a request left for a video over the cap")
    }

    func testAnEmptyMyStoryAudienceUploadsNothing() async throws {
        let (rose, sender) = try await rose(peers: [])
        let video = try await video()
        let before = rose.server.requests.count

        try await sender.sendMediaStory(video, caption: nil)

        XCTAssertEqual(rose.server.requests.count, before, "media was uploaded or posted for an empty audience")
    }

    func testAListWhoseMembersAreAllIneligibleUploadsNothing() async throws {
        let (rose, sender) = try await rose(peers: ["mara"])
        let lists = StoryListStore(database: rose.database)
        let list = try lists.createList(name: "Gone quiet", acis: [UUID().uuidString.lowercased()])
        let video = try await video()
        let before = rose.server.requests.count

        try await sender.sendListMediaStory(video, caption: nil, listID: list.id, lists: lists)

        XCTAssertEqual(rose.server.requests.count, before, "media was uploaded for a list nobody can receive")
    }
}
