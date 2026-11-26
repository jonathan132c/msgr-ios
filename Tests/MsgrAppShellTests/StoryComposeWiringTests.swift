import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrProtocol
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.14-IOS: the composer's Post through the PRODUCTION seam (`AppEnvironment.makeStoryComposeSeams`) over the
/// stubbed relay, driven by the production `StoryComposerModel`: a post is one `story` batch to each accepted peer and
/// closes the composer; a relay that refuses keeps the composer open with its content.
@MainActor
final class StoryComposeWiringTests: XCTestCase {
    private var authorKeys: ShellFixture?
    private static let mara = StoriesFixture.mara

    override func tearDown() async throws {
        authorKeys?.remove()
    }

    private var maraRoute: String {
        "PUT /v1/messages/\(Self.mara)"
    }

    /// An empty store with one accepted 1:1 with Mara.
    private func shell() throws -> StoryViewerShell {
        try StoryViewerShell { database in
            _ = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.mara)
        }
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

    private func composer(_ shell: StoryViewerShell, closed: @escaping @MainActor () -> Void) -> StoryComposerModel {
        StoryComposerModel(
            seams: shell.environment.makeStoryComposeSeams(
                credential: shell.fixture.credential, client: shell.fixture.server.client
            ),
            onClose: closed
        )
    }

    func testPostIsOneStoryBatchToTheAcceptedPeerAndClosesTheComposer() async throws {
        let shell = try shell()
        defer { shell.remove() }
        try await serveMaraKeys(on: shell)
        shell.fixture.server.on(maraRoute, RouteResponse(status: 200, body: Data("{}".utf8)))
        var closed = false
        let model = composer(shell) { closed = true }

        model.updateText("Moving day is Sunday. Pizza for anyone with a dolly.")
        model.selectBackground("#1F5F8B")
        await model.post()

        XCTAssertTrue(closed, "success dismisses the composer")
        XCTAssertFalse(model.postFailed)
        let puts = shell.fixture.server.requests(maraRoute)
        XCTAssertEqual(puts.count, 1, "exactly one batch, to the one accepted peer")
        let batch = try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: XCTUnwrap(puts.first?.httpBody))
        XCTAssertEqual(batch.messages.map(\.type), ["story"])
    }

    /// MSGR-23.17-IOS: a successful post is recorded as the account's own story (the My story card's preview) through
    /// the production seam, after the relay accepted it.
    func testSuccessfulPostRecordsOwnStory() async throws {
        let shell = try shell()
        defer { shell.remove() }
        try await serveMaraKeys(on: shell)
        shell.fixture.server.on(maraRoute, RouteResponse(status: 200, body: Data("{}".utf8)))
        let model = composer(shell) {}
        model.updateText("First story")
        model.selectBackground("#1F5F8B")

        await model.post()

        let own = try StoryStore(database: shell.fixture.database).ownStories()
        XCTAssertEqual(own.map(\.body), ["First story"])
        XCTAssertEqual(own.first?.kind, .text)
        XCTAssertEqual(own.first?.background, "#1F5F8B")
        XCTAssertEqual(try StoryStore(database: shell.fixture.database).snapshot().count, 0, "never a received row")
    }

    /// A refused send records nothing: the card must never show a story nobody received.
    func testFailedPostRecordsNothing() async throws {
        let shell = try shell()
        defer { shell.remove() }
        try await serveMaraKeys(on: shell)
        shell.fixture.server.on(maraRoute, RouteResponse(status: 500, body: Data("{}".utf8)))
        let model = composer(shell) {}
        model.updateText("Moving day")

        await model.post()

        XCTAssertTrue(model.postFailed)
        XCTAssertTrue(try StoryStore(database: shell.fixture.database).ownStories().isEmpty)
    }

    func testARefusedPostKeepsTheComposerOpenWithItsContent() async throws {
        let shell = try shell()
        defer { shell.remove() }
        try await serveMaraKeys(on: shell)
        shell.fixture.server.on(maraRoute, RouteResponse(status: 500, body: Data("{}".utf8)))
        var closed = false
        let model = composer(shell) { closed = true }
        model.updateText("Moving day")
        model.cycleFont()
        model.selectBackground("#1F5F8B")

        await model.post()

        XCTAssertFalse(closed, "a failure never dismisses")
        XCTAssertTrue(model.postFailed)
        XCTAssertEqual(model.text, "Moving day")
        XCTAssertEqual(model.font, "body")
        XCTAssertEqual(model.background, "#1F5F8B")
        XCTAssertEqual(shell.fixture.server.requests(maraRoute).count, 1)
    }

    // MARK: - MSGR-23.15-IOS: a group story through the production seam

    private var groupRoute: String {
        "PUT /v1/groups/\(StoriesFixture.group)/messages"
    }

    /// An accepted 1:1 with Mara and Tenants Union, a confirmed group whose other member is Mara.
    private func groupShell() throws -> StoryViewerShell {
        try StoryViewerShell { database in
            _ = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.mara)
            _ = try GroupStore(database: database).save(GroupRecord(
                id: StoriesFixture.group, key: Data(repeating: 7, count: 32), revision: 1, name: "Tenants Union",
                members: [GroupMember(aci: Self.mara, role: .member)]
            ))
        }
    }

    /// The composer lists Tenants Union from the shared store and selects it.
    private func groupComposer(
        _ shell: StoryViewerShell,
        closed: @escaping @MainActor () -> Void
    ) async -> StoryComposerModel {
        let model = composer(shell, closed: closed)
        await model.loadGroups()
        let listed = StoryGroupAudience(id: StoriesFixture.group, name: "Tenants Union", memberCount: 1)
        XCTAssertEqual(model.groups, [listed])
        model.selectAudience(.group(id: StoriesFixture.group))
        XCTAssertEqual(model.audience, .group(id: StoriesFixture.group))
        return model
    }

    /// AC1: Tenants Union selected → exactly ONE group send naming its id, every item envelope type `story`, and no
    /// 1:1 story envelope (Mara's 1:1 traffic is the sender-key hand-off only).
    func testAGroupPostIsOneStoryGroupSendAndNoOneToOneStory() async throws {
        let shell = try groupShell()
        defer { shell.remove() }
        try await serveMaraKeys(on: shell)
        shell.fixture.server.on(maraRoute, RouteResponse(status: 200, body: Data("{}".utf8)))
        shell.fixture.server.on(groupRoute, RouteResponse(status: 200, body: Data("{}".utf8)))
        var closed = false
        let model = await groupComposer(shell) { closed = true }
        model.updateText("Moving day is Sunday. Pizza for anyone with a dolly.")

        await model.post()

        XCTAssertTrue(closed, "success dismisses to the Stories tab")
        XCTAssertFalse(model.postFailed)
        let sends = shell.fixture.server.requests(groupRoute)
        XCTAssertEqual(sends.count, 1, "exactly one group send, to Tenants Union's id")
        let batch = try MsgrWire.makeDecoder().decode(GroupMessageBatch.self, from: XCTUnwrap(sends.first?.httpBody))
        XCTAssertEqual(batch.messages.map(\.type), ["story"])
        XCTAssertEqual(batch.messages.map(\.destinationAci), [Self.mara])
        let oneToOne = try shell.fixture.server.requests(maraRoute).map {
            try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: XCTUnwrap($0.httpBody))
        }
        XCTAssertFalse(oneToOne.flatMap { $0.messages.map(\.type) }.contains("story"), "a 1:1 story envelope left")
    }

    /// A relay that refuses the group send keeps the composer open with its content and its group selection.
    func testARefusedGroupPostKeepsTheContentAndTheSelection() async throws {
        let shell = try groupShell()
        defer { shell.remove() }
        try await serveMaraKeys(on: shell)
        shell.fixture.server.on(maraRoute, RouteResponse(status: 200, body: Data("{}".utf8)))
        shell.fixture.server.on(groupRoute, RouteResponse(status: 500, body: Data("{}".utf8)))
        var closed = false
        let model = await groupComposer(shell) { closed = true }
        model.updateText("Moving day")

        await model.post()

        XCTAssertFalse(closed, "a failure never dismisses")
        XCTAssertTrue(model.postFailed)
        XCTAssertEqual(model.text, "Moving day")
        XCTAssertEqual(model.audience, .group(id: StoriesFixture.group))
        XCTAssertEqual(shell.fixture.server.requests(groupRoute).count, 1)
    }

    func testWithoutACredentialNothingIsPosted() async throws {
        let shell = try shell()
        defer { shell.remove() }
        let seams = shell.environment.makeStoryComposeSeams(credential: nil, client: shell.fixture.server.client)

        do {
            try await seams.post(StoryComposePayload(body: "x", background: "#3E6B14", font: "display", link: nil))
            XCTFail("a post without a credential succeeded")
        } catch {
            XCTAssertEqual(error as? StoryPostFailure, .unavailable)
        }
        XCTAssertTrue(shell.fixture.server.requests.isEmpty)
    }

    /// DEBUG UI-test recording: the payload reaches the probe unchanged; `fail` scripts a refusal.
    func testTheUITestRecorderRelaysThePayloadUnchangedOrFailsWhenScripted() throws {
        let payload = StoryComposePayload(body: "Hi", background: "#1F5F8B", font: "mono", link: "https://example.com")

        try UITestStoryPosts.post(payload, arguments: [])
        XCTAssertEqual(UITestStoryPosts.lastPosted, "Hi|#1F5F8B|mono|https://example.com|my-story")
        let group = StoryComposePayload(
            body: "Hi", background: "#1F5F8B", font: "mono", link: nil, audience: .group(id: StoriesFixture.group)
        )
        try UITestStoryPosts.post(group, arguments: [])
        XCTAssertEqual(UITestStoryPosts.lastPosted, "Hi|#1F5F8B|mono|none|group:\(StoriesFixture.group)")

        XCTAssertThrowsError(try UITestStoryPosts.post(payload, arguments: [UITestStoryPosts.argument, "fail"]))
        XCTAssertTrue(UITestStoryPosts.fails(arguments: [UITestStoryPosts.argument, "fail"]))
        XCTAssertFalse(UITestStoryPosts.fails(arguments: [UITestStoryPosts.argument, "success"]))
    }
}
