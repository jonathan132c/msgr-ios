import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrProtocol
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.6-IOS: the viewer's Send and React through the PRODUCTION seams (`AppEnvironment.makeStoryViewerSeams`)
/// over the stubbed relay — each is exactly one `PUT /messages` to the story's author, encrypted to her real prekeys,
/// and lands in this account's 1:1 with her; opening and viewing with the reply bar still submits nothing.
@MainActor
final class StoryReplyWiringTests: XCTestCase {
    private var authorKeys: ShellFixture?

    override func tearDown() async throws {
        authorKeys?.remove()
    }

    private var maraRoute: String {
        "PUT /v1/messages/\(StoriesFixture.mara)"
    }

    /// Serves real prekeys as Mara's bundle on `shell`'s relay and accepts submissions to her.
    private func serveMara(on shell: StoryViewerShell) async throws {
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
        shell.fixture.server.on("GET /v1/keys/\(StoriesFixture.mara)/*", RouteResponse(status: 200, body: body))
        shell.fixture.server.on(maraRoute, RouteResponse(status: 204, body: Data()))
    }

    private func puts(_ shell: StoryViewerShell) -> [String] {
        shell.fixture.server.requests.map(RouteStubURLProtocol.route(of:)).filter { $0.hasPrefix("PUT ") }
    }

    func testSendIsOneTextToTheAuthorAndClearsTheField() async throws {
        let shell = try StoryViewerShell()
        defer { shell.remove() }
        try await serveMara(on: shell)
        let stories = await shell.stories()
        defer { stories.stop() }
        let viewer = try await shell.open("Mara Okafor", in: stories)
        XCTAssertEqual(viewer.replyPlaceholder, "Reply to Mara…")

        viewer.replyText = "Count me in"
        await viewer.sendReply()

        XCTAssertEqual(viewer.replyText, "", "the field cleared once the reply went out")
        XCTAssertEqual(puts(shell), [maraRoute], "exactly one envelope, to the author")
        let conversation = try XCTUnwrap(shell.store.directConversationID(authorAci: StoriesFixture.mara))
        let reply = try XCTUnwrap(
            MessageStore(database: shell.fixture.database).snapshot(conversationID: conversation).messages
                .first { $0.body == "Count me in" }
        )
        XCTAssertEqual(reply.status, .sent)
        XCTAssertEqual(reply.story?.excerpt, .text(StoriesFixture.tomatoes))
    }

    func testReactIsOneStoryReactionToTheAuthor() async throws {
        let shell = try StoryViewerShell()
        defer { shell.remove() }
        try await serveMara(on: shell)
        let stories = await shell.stories()
        defer { stories.stop() }
        let viewer = try await shell.open("Mara Okafor", in: stories)

        await viewer.react("❤️")

        XCTAssertEqual(puts(shell), [maraRoute])
        let conversation = try XCTUnwrap(shell.store.directConversationID(authorAci: StoriesFixture.mara))
        let rows = try MessageStore(database: shell.fixture.database).snapshot(conversationID: conversation).messages
        XCTAssertEqual(rows.map(\.systemType), [.storyReaction])
    }

    /// The named privacy regression with the reply bar wired: focusing and leaving the field, holding, paging and
    /// closing submit no envelope at all. Red against a seam that sends on focus or on view.
    func testViewingWithTheReplyBarWiredSubmitsNothing() async throws {
        let shell = try StoryViewerShell()
        defer { shell.remove() }
        try await serveMara(on: shell)
        let stories = await shell.stories()
        defer { stories.stop() }
        let viewer = try await shell.open("Mara Okafor", in: stories)
        viewer.setReplyFocused(true)
        viewer.replyText = "draft only"
        viewer.setReplyFocused(false)
        viewer.next()
        await StoryViewerShell.wait("the third story showed") { viewer.index == 2 }
        await viewer.viewedWrite?.value
        viewer.dismiss()

        XCTAssertEqual(puts(shell), [], "viewing reached the author")
        XCTAssertTrue(shell.fixture.server.requests.isEmpty, "viewing reached the relay")
    }
}
