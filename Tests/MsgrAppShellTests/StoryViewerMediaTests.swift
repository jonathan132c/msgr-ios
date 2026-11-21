import CryptoKit
import Foundation
@testable import MsgrAppShell
import MsgrProtocol
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.12-IOS: a photo story through the production media seam — MSGR-5.5-IOS's download, digest check BEFORE
/// decryption and protected temp file — over a stubbed relay and object store. A digest failure (decryption refused)
/// and a download failure are separate cases: both read "Couldn't load this story", leave no plaintext and move on
/// after 5 s on the one clock, and only the first ever downloaded the ciphertext.
@MainActor
final class StoryViewerMediaTests: XCTestCase {
    private static let pat = "00000000-0000-4000-8000-000000000031"
    private let plaintext = Data((0 ..< 4096).map { UInt8($0 % 251) })
    private let attachmentID = UUID().uuidString.lowercased()

    private var urlRoute: String {
        "GET /v1/attachments/\(attachmentID)/download-url"
    }

    private var objectRoute: String {
        "GET /objects/\(attachmentID)"
    }

    /// Pat Lee's row: a photo (2 min old) whose pointer carries `digest`, then a text story.
    private func makeShell(digest: (Data) -> Data) throws -> (StoryViewerShell, Data) {
        let key = AttachmentCipher.generateKey()
        let nonce = AttachmentCipher.generateNonce()
        let ciphertext = try AttachmentCipher.seal(plaintext, key: key, nonce: nonce)
        let pointer = #"{"attachmentId":"\#(attachmentID)","key":"\#(key.base64EncodedString())","#
            + #""nonce":"\#(nonce.base64EncodedString())","digest":"\#(digest(ciphertext).base64EncodedString())","#
            + #""size":\#(plaintext.count),"contentType":"image/jpeg","viewOnce":false}"#
        let shell = try StoryViewerShell { database in
            try ConversationStore(database: database).insertConversation(NewConversation(
                id: "pat", kind: .direct, title: "Pat Lee", recipientAci: Self.pat
            ))
            let stories = StoryStore(database: database)
            let now = StoriesFixture.now
            _ = try stories.receive(
                NewStory(timestamp: now - 120_000, attachmentJSON: pointer, caption: "Dawn"),
                authorAci: Self.pat, guid: "photo", receivedAt: now
            )
            _ = try stories.receive(
                NewStory(timestamp: now - 60000, body: "after", background: "#1F5F8B", font: "body"),
                authorAci: Self.pat, guid: "text", receivedAt: now
            )
        }
        return (shell, ciphertext)
    }

    /// The relay's presigned-URL answer, pointing at the stub object store.
    private func presigned(_ shell: StoryViewerShell) -> RouteResponse {
        .json(200, #"{"downloadUrl":"https://\#(shell.fixture.server.host)/objects/\#(attachmentID)"}"#)
    }

    func testADigestMismatchShowsTheFailureLeavesNoPlaintextAndMovesOnAfterFiveSeconds() async throws {
        let (shell, ciphertext) = try makeShell { _ in Data(SHA256.hash(data: Data("another object".utf8))) }
        defer { shell.remove() }
        shell.fixture.server.on(urlRoute, presigned(shell))
        shell.fixture.server.on(objectRoute, RouteResponse(status: 200, body: ciphertext))
        let stories = await shell.stories()
        defer { stories.stop() }
        let viewer = try await shell.open("Pat Lee", in: stories)
        await StoryViewerShell.wait("the photo failed its digest") { viewer.media == .failed(.decrypt) }
        XCTAssertEqual(StoryViewerPresenter.loadFailed, "Couldn't load this story")
        XCTAssertEqual(shell.fixture.server.requests(objectRoute).count, 1, "the ciphertext was downloaded")
        XCTAssertEqual(StoryViewerShell.files(under: shell.attachmentRoot), [], "a plaintext or partial file remains")

        shell.clock.advance(milliseconds: 4999)
        viewer.tick()
        XCTAssertEqual(viewer.index, 0)
        shell.clock.advance(milliseconds: 1)
        viewer.tick()
        XCTAssertEqual(viewer.index, 1, "the failed story moves on after 5 s")
        XCTAssertEqual(viewer.current?.body, "after")
    }

    func testADownloadFailureNeverReachesDecryptionAndAlsoMovesOn() async throws {
        let (shell, _) = try makeShell { Data(SHA256.hash(data: $0)) }
        defer { shell.remove() }
        shell.fixture.server.on(urlRoute, .json(404, "{}"))
        let stories = await shell.stories()
        defer { stories.stop() }
        let viewer = try await shell.open("Pat Lee", in: stories)
        await StoryViewerShell.wait("the photo failed to download") { viewer.media == .failed(.download) }
        XCTAssertEqual(shell.fixture.server.requests(objectRoute).count, 0)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: shell.attachmentRoot.path), "ingest ran after a failed download"
        )
        shell.clock.advance(milliseconds: 5000)
        viewer.tick()
        XCTAssertEqual(viewer.index, 1)
    }

    func testAMatchingDigestShowsTheDecryptedPhotoAndClosingDeletesIt() async throws {
        let (shell, ciphertext) = try makeShell { Data(SHA256.hash(data: $0)) }
        defer { shell.remove() }
        shell.fixture.server.on(urlRoute, presigned(shell))
        shell.fixture.server.on(objectRoute, RouteResponse(status: 200, body: ciphertext))
        let stories = await shell.stories()
        defer { stories.stop() }
        let viewer = try await shell.open("Pat Lee", in: stories)
        await StoryViewerShell.wait("the photo decrypted") {
            if case .ready = viewer.media {
                return true
            }
            return false
        }
        guard case let .ready(file) = viewer.media else { return XCTFail("no photo file") }
        XCTAssertEqual(try Data(contentsOf: file), plaintext)
        XCTAssertEqual(
            StoryViewerShell.files(under: shell.attachmentRoot).map(\.lastPathComponent), [file.lastPathComponent],
            "only the protected temp file is on disk"
        )
        viewer.dismiss()
        XCTAssertEqual(StoryViewerShell.files(under: shell.attachmentRoot), [], "closing leaves no plaintext")
        XCTAssertNil(stories.viewer)
    }

    func testTheTempFileIsNamedForItsContentType() {
        XCTAssertEqual(StoryMediaLoader.fileName(contentType: "video/mp4"), "story.mp4")
        XCTAssertEqual(StoryMediaLoader.fileName(contentType: "video/quicktime"), "story.mov")
        XCTAssertEqual(StoryMediaLoader.fileName(contentType: "video/webm"), "story.mp4")
        XCTAssertEqual(StoryMediaLoader.fileName(contentType: "image/png"), "story.png")
        XCTAssertEqual(StoryMediaLoader.fileName(contentType: "image/gif"), "story.gif")
        XCTAssertEqual(StoryMediaLoader.fileName(contentType: "image/heic"), "story.heic")
        XCTAssertEqual(StoryMediaLoader.fileName(contentType: "image/jpeg"), "story.jpg")
    }
}
