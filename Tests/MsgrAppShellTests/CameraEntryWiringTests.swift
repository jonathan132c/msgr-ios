import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrCameraFeature
@testable import MsgrProtocol
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-31.10-IOS: the conversation and Stories entries through the PRODUCTION seams (`makeCameraSendSeams`) over a
/// real encrypted store and the stubbed relay, driven by the production `CameraSendModel`. A conversation entry
/// delivers exactly ONE message, to that conversation only, and posts no story; a Stories entry posts exactly one story
/// (envelope type `story`) and sends no chat message. The one camera factory hands every entry its destination.
@MainActor
final class CameraEntryWiringTests: XCTestCase {
    private var authorKeys: ShellFixture?
    private static let mara = StoriesFixture.mara
    private static let dad = "00000000-0000-4000-8000-0000000000d1"

    override func tearDown() async throws {
        authorKeys?.remove()
    }

    /// Mara and Dad, two accepted 1:1 chats; answers Mara's conversation id.
    private func shell() throws -> (shell: StoryViewerShell, mara: String) {
        var mara = ""
        let shell = try StoryViewerShell { database in
            let conversations = ConversationStore(database: database)
            mara = try conversations.openOrCreateDirectConversation(aci: Self.mara)
            _ = try conversations.openOrCreateDirectConversation(aci: Self.dad)
        }
        return (shell, mara)
    }

    /// The review over the production seams, sending to `destination`, with its capture written to the store.
    private func review(
        _ destination: CameraSendDestination, on shell: StoryViewerShell
    ) throws -> (model: CameraSendModel, capture: CameraCapture) {
        let objectID = UUID().uuidString.lowercased()
        let host = try XCTUnwrap(shell.fixture.server.client.baseURL.host())
        let target = "https://\(host)/objects/\(objectID)?X-Amz-Signature=a"
        shell.fixture.server.on(
            "POST /v1/attachments/upload-url",
            RouteResponse(
                status: 200,
                body: Data(#"{"attachmentId":"\#(objectID)","uploadUrl":"\#(target)","uploadHeaders":{}}"#.utf8)
            )
        )
        shell.fixture.server.on("PUT /objects/\(objectID)", RouteResponse(status: 200, body: Data()))
        let credential = shell.fixture.credential
        let seams = shell.environment.makeCameraSendSeams(
            client: shell.fixture.server.client, hdDefaults: MemoryHDDefaultMemo()
        ) { credential }
        let store = CameraCaptureStore(base: shell.fixture.directory.appendingPathComponent("camera"))
        let capture = try store.write(UITestCameraFixture.photo)
        let model = CameraSendModel(
            destination: destination, capture: capture, seams: seams, store: store,
            onBack: {}, onClose: {}, onSend: {}
        )
        return (model, capture)
    }

    /// Every `PUT /v1/messages/<aci>` the relay saw, by route.
    private func messagePuts(on shell: StoryViewerShell) -> [String] {
        shell.fixture.server.requests.map(RouteStubURLProtocol.route(of:)).filter { $0.hasPrefix("PUT /v1/messages/") }
    }

    private func envelopeTypes(_ route: String, on shell: StoryViewerShell) throws -> [String] {
        try shell.fixture.server.requests(route).flatMap { request in
            try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: XCTUnwrap(request.httpBody))
                .messages.map(\.type)
        }
    }

    // MARK: AC1

    func testAConversationEntryDeliversOneMessageToThatConversationOnly() async throws {
        let (shell, mara) = try shell()
        defer { shell.remove() }
        try await serveKeys(on: shell)
        let (model, _) = try review(.conversation(id: mara), on: shell)

        await model.start()
        XCTAssertEqual(model.recipients, [], "a conversation entry read the recipients")
        model.send()
        await model.sendTask?.value

        XCTAssertEqual(shell.fixture.server.requests("POST /v1/attachments/upload-url").count, 1, "one upload")
        XCTAssertEqual(messagePuts(on: shell), ["PUT /v1/messages/\(Self.mara)"], "not one message to Mara only")
        let types = try envelopeTypes("PUT /v1/messages/\(Self.mara)", on: shell)
        XCTAssertFalse(types.isEmpty)
        XCTAssertFalse(types.contains("story"), "a conversation entry posted a story")
        let entries = try ConversationStore(database: shell.fixture.database).snapshot(ChatListQuery()).entries
        XCTAssertEqual(entries.first?.id, mara, "the conversation's message is not its latest")
        XCTAssertEqual(entries.first?.outgoingTick, .sent)
    }

    // MARK: AC2

    func testAStoriesEntryPostsOneStoryAndNoChatMessage() async throws {
        let (shell, _) = try shell()
        defer { shell.remove() }
        try await serveKeys(on: shell)
        let (model, capture) = try review(.stories, on: shell)

        await model.start()
        XCTAssertEqual(model.sendLabel, "Send to 1")
        model.send()
        await model.sendTask?.value

        XCTAssertEqual(shell.fixture.server.requests("POST /v1/attachments/upload-url").count, 1, "one upload")
        // My story reaches every accepted chat's devices as ONE story envelope batch each, never a chat message.
        for aci in [Self.mara, Self.dad] {
            let types = try envelopeTypes("PUT /v1/messages/\(aci)", on: shell)
            XCTAssertEqual(Set(types), ["story"], "\(aci) got something other than the story")
            XCTAssertEqual(shell.fixture.server.requests("PUT /v1/messages/\(aci)").count, 1, "not one story post")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: capture.fileURL.path), "the posted capture was kept")
    }

    // MARK: The one entry factory

    func testTheOneCameraFactoryCarriesEachEntrysDestination() {
        let seams = CameraSendSeams(recipients: { [] }, send: { _ in CameraSendResult() }, hdDefault: { false })
        let chatList = CameraWiring.makeSession(arguments: [], destination: .chatList, seams: seams)
        XCTAssertEqual(chatList.destination, .chatList)
        XCTAssertNil(chatList.pickerOverride, "the chat list's camera lost its photo picker")
        let conversation = CameraEntry.conversation("c-1", arguments: [], seams: seams)
        XCTAssertEqual(conversation.destination, .conversation(id: "c-1"))
        XCTAssertNil(conversation.pickerOverride, "a conversation's camera lost its photo picker")
        let picked = PickerTaps()
        let stories = CameraEntry.stories(arguments: [], seams: seams) { picked.count += 1 }
        XCTAssertEqual(stories.destination, .stories)
        stories.pickerOverride?()
        XCTAssertEqual(picked.count, 1, "the Stories camera's picker does not hand over to the story composer")
        // The two entries wire no QR chip action, so they read no code (no chip with a dead Copy).
        XCTAssertTrue(chatList.model.detectsQR, "the chat list's camera stopped reading QR codes")
        XCTAssertFalse(conversation.model.detectsQR, "a conversation's camera reads QR codes it cannot act on")
        XCTAssertFalse(stories.model.detectsQR, "the Stories camera reads QR codes it cannot act on")
    }

    /// Serves real prekeys as Mara's and Dad's bundles on `shell`'s relay (the shared `CameraSendRoundTrip` helper),
    /// and accepts their messages.
    private func serveKeys(on shell: StoryViewerShell) async throws {
        let keys = try ShellFixture()
        authorKeys = keys
        let store = MsgrSignalProtocolStore(database: keys.database, keychain: keys.keychain)
        try await CameraSendRoundTrip.serveKeys(
            of: keys, store: store, on: shell.fixture.server, as: [Self.mara, Self.dad]
        )
        for aci in [Self.mara, Self.dad] {
            shell.fixture.server.on("PUT /v1/messages/\(aci)", RouteResponse(status: 200, body: Data("{}".utf8)))
        }
    }
}

/// Counts the Stories camera's photo picker taps.
@MainActor
private final class PickerTaps {
    var count = 0
}
