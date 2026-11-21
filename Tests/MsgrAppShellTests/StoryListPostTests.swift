import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.16-IOS AC2 through the PRODUCTION seam (`AppEnvironment.makeStoryComposeSeams` → `StoryPostSender` →
/// `MessageSender.sendListStory`) over a real encrypted database and the stubbed relay, driven by the production
/// `StoryComposerModel`: a stored list of three acis — one accepted, one since blocked, one now pending — sends story
/// envelopes only to the accepted aci's devices; after a relaunch (the same file reopened, the seams rebuilt) the list
/// is still offered from its stored `story_lists` row.
@MainActor
final class StoryListPostTests: XCTestCase {
    private var peerKeys: ShellFixture?
    private static let mara = StoriesFixture.mara
    private static let blocked = "00000000-0000-4000-8000-0000000000b1"
    private static let pending = "00000000-0000-4000-8000-0000000000c1"

    override func tearDown() async throws {
        peerKeys?.remove()
    }

    /// Mara accepted, the blocked peer's chat blocked, the pending peer's chat a message request, and Close friends
    /// naming all three.
    private func shell() throws -> (StoryViewerShell, StoryListAudience) {
        var created: StoryListAudience?
        let shell = try StoryViewerShell { database in
            let conversations = ConversationStore(database: database)
            _ = try conversations.openOrCreateDirectConversation(aci: Self.mara)
            let blockedID = try conversations.openOrCreateDirectConversation(aci: Self.blocked)
            try conversations.setBlocked(true, conversationID: blockedID)
            try conversations.insertConversation(NewConversation(
                id: "pending", kind: .direct, title: "A Stranger", recipientAci: Self.pending, isMessageRequest: true
            ))
            created = try StoryListStore(database: database).createList(
                name: "Close friends", acis: [Self.mara, Self.blocked, Self.pending]
            )
        }
        return try (shell, XCTUnwrap(created))
    }

    /// Serves real prekeys as Mara's bundle on `shell`'s relay (the other two must never be asked for).
    private func serveMaraKeys(on shell: StoryViewerShell) async throws {
        let keys = try ShellFixture()
        peerKeys = keys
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
        shell.fixture.server.on("PUT /v1/messages/\(Self.mara)", RouteResponse(status: 200, body: Data("{}".utf8)))
    }

    /// Every request the shell's relay saw that names `aci` anywhere in its route.
    private func requests(naming aci: String, on shell: StoryViewerShell) -> [String] {
        shell.fixture.server.requests.map(RouteStubURLProtocol.route(of:)).filter { $0.contains(aci) }
    }

    func testAListPostSendsStoryEnvelopesOnlyToTheRemainingAcisDevices() async throws {
        let (shell, list) = try shell()
        defer { shell.remove() }
        try await serveMaraKeys(on: shell)
        var closed = false
        let model = StoryComposerModel(
            seams: shell.environment.makeStoryComposeSeams(
                credential: shell.fixture.credential, client: shell.fixture.server.client
            ),
            onClose: { closed = true }
        )
        await model.loadLists()
        XCTAssertEqual(model.lists, [list])
        model.selectAudience(.list(id: list.id))
        model.updateText("Close friends only")

        await model.post()

        XCTAssertTrue(closed, "success dismisses the composer")
        XCTAssertFalse(model.postFailed)
        let puts = shell.fixture.server.requests("PUT /v1/messages/\(Self.mara)")
        XCTAssertEqual(puts.count, 1, "exactly one batch, to the one remaining member")
        let batch = try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: XCTUnwrap(puts.first?.httpBody))
        XCTAssertEqual(batch.messages.map(\.type), ["story"], "every item to Mara's devices is envelope type story")
        XCTAssertEqual(requests(naming: Self.blocked, on: shell), [], "the member since blocked was sent to")
        XCTAssertEqual(requests(naming: Self.pending, on: shell), [], "the member now pending was sent to")
        let putRoutes = shell.fixture.server.requests.map(RouteStubURLProtocol.route(of:)).filter {
            $0.hasPrefix("PUT /v1/messages/")
        }
        XCTAssertEqual(putRoutes, ["PUT /v1/messages/\(Self.mara)"])
    }

    /// Relaunch: the database file is closed and reopened, the environment and seams rebuilt; Close friends is still
    /// offered with its three stored members, read only from the reopened store.
    func testAfterARelaunchTheListIsStillOfferedFromItsStoredRow() async throws {
        let (shell, list) = try shell()
        defer { shell.remove() }
        let url = shell.fixture.directory.appendingPathComponent(MsgrDatabase.fileName)
        try shell.fixture.database.close()

        let reopened = try MsgrDatabase.open(at: url, keychain: shell.fixture.keychain)
        XCTAssertEqual(reopened.migrationsAppliedAtOpen, [], "the same store, nothing to migrate")
        let launch = LaunchDatabase { () throws(MsgrStorageError) in reopened }
        let environment = AppEnvironment(
            baseURL: shell.fixture.server.client.baseURL,
            keychain: shell.fixture.keychain,
            database: launch,
            preferences: PrivacyPreferencesCache(database: launch),
            profiles: ProfileHub(database: launch, baseURL: shell.fixture.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: shell.attachmentRoot),
            attachmentTransport: URLSessionAttachmentTransport(session: shell.session)
        )
        let model = StoryComposerModel(
            seams: environment.makeStoryComposeSeams(
                credential: shell.fixture.credential, client: shell.fixture.server.client
            )
        )

        await model.loadLists()

        XCTAssertEqual(model.lists, [StoryListAudience(id: list.id, name: "Close friends", memberCount: 3)])
        model.selectAudience(.list(id: list.id))
        XCTAssertEqual(model.audience, .list(id: list.id), "the stored list can be chosen again")
        XCTAssertEqual(
            try StoryListStore(database: reopened).members(listID: list.id),
            [Self.mara, Self.blocked, Self.pending].sorted()
        )
    }

    /// The editor's people come through the production seam as opaque handles (never an aci), and saving resolves
    /// them back to exactly the chosen acis in a stored list the composer then selects.
    func testTheEditorSavesTheChosenPeopleThroughOpaqueHandles() async throws {
        let (shell, _) = try shell()
        defer { shell.remove() }
        let seams = shell.environment.makeStoryComposeSeams(
            credential: shell.fixture.credential, client: shell.fixture.server.client
        )
        let model = StoryComposerModel(seams: seams)
        model.beginNewList()
        let editor = try XCTUnwrap(model.listEditor)

        await editor.load()
        XCTAssertEqual(editor.people.count, 1, "only the accepted, unblocked chat is offered")
        XCTAssertFalse(editor.people.contains { $0.id == Self.mara || $0.name.contains(Self.mara) }, "an aci leaked")
        editor.name = "Just Mara"
        let only = try XCTUnwrap(editor.people.first)
        editor.toggle(only.id)
        await editor.save()

        XCTAssertNil(model.listEditor, "a saved list closes the editor")
        let saved = try XCTUnwrap(model.lists.first { $0.name == "Just Mara" })
        XCTAssertEqual(model.audience, .list(id: saved.id), "the new list is selected")
        XCTAssertEqual(try StoryListStore(database: shell.fixture.database).members(listID: saved.id), [Self.mara])
        do {
            _ = try await seams.createList("Forged", [Self.mara])
            XCTFail("a raw aci was accepted as a handle")
        } catch {
            XCTAssertEqual(error as? StoryPostFailure, .unavailable)
        }
    }

    /// DEBUG UI-test recording of a list post: `list:<id>:<acis>`, the acis as the production path resolves them.
    func testTheUITestRecorderNamesTheListAndItsResolvedRecipients() throws {
        let payload = StoryComposePayload(
            body: "Hi", background: "#1F5F8B", font: "mono", link: nil, audience: .list(id: "l1")
        )
        try UITestStoryPosts.post(payload, listRecipients: [Self.mara, "b"], arguments: [])
        XCTAssertEqual(UITestStoryPosts.lastPosted, "Hi|#1F5F8B|mono|none|list:l1:\(Self.mara),b")
    }
}
