import Foundation
import MsgrAPI
@testable import MsgrAppShell
@testable import MsgrCameraFeature
@testable import MsgrProtocol
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-31.14-IOS: the camera review's PRODUCTION seams (`AppEnvironment.makeCameraSendSeams`) over a real encrypted
/// store and the stubbed relay. The Send to sheet lists the conversation picker's chats (accepted, unblocked — never a
/// request or a blocked chat; ids and titles only, a group with its member count), and Send runs the capture through
/// MsgrProtocol's single send pipeline: one upload, then the chat's message, its row moved to the top of the chat list.
@MainActor
final class CameraSendWiringTests: XCTestCase {
    private var authorKeys: ShellFixture?
    private static let mara = StoriesFixture.mara

    override func tearDown() async throws {
        authorKeys?.remove()
    }

    /// Mara (accepted), a blocked chat, a message request, an untitled chat and an older chat with a message.
    private func shell() throws -> (shell: StoryViewerShell, ids: [String: String]) {
        var ids: [String: String] = [:]
        let shell = try StoryViewerShell { database in
            let conversations = ConversationStore(database: database)
            let mara = UUID().uuidString.lowercased()
            try conversations.insertConversation(
                NewConversation(id: mara, kind: .direct, title: "Mara Okafor", recipientAci: Self.mara)
            )
            ids["mara"] = mara
            let blocked = try conversations.openOrCreateDirectConversation(aci: UUID().uuidString.lowercased())
            try conversations.setBlocked(true, conversationID: blocked)
            ids["blocked"] = blocked
            let request = UUID().uuidString.lowercased()
            try conversations.insertConversation(
                NewConversation(id: request, kind: .direct, title: "Stranger", isMessageRequest: true)
            )
            ids["request"] = request
            let older = UUID().uuidString.lowercased()
            try conversations.insertConversation(NewConversation(id: older, kind: .group, title: "Older"))
            try conversations.insertMessage(
                NewMessage(id: UUID().uuidString.lowercased(), conversationID: older, timestamp: 1000, body: "old")
            )
            ids["older"] = older
        }
        return (shell, ids)
    }

    func testRecipientsAreTheAcceptedUnblockedChatsWithoutAnAci() async throws {
        let (shell, ids) = try shell()
        defer { shell.remove() }
        let seams = shell.environment.makeCameraSendSeams(hdDefaults: MemoryHDDefaultMemo()) { nil }

        let recipients = try await seams.recipients()

        let listed = Set(recipients.map(\.id))
        XCTAssertTrue(try listed.contains(XCTUnwrap(ids["mara"])))
        XCTAssertFalse(try listed.contains(XCTUnwrap(ids["blocked"])), "a blocked chat is offered")
        XCTAssertFalse(try listed.contains(XCTUnwrap(ids["request"])), "a message request is offered")
        XCTAssertEqual(recipients.first { $0.id == ids["mara"] }?.title, "Mara Okafor")
        XCTAssertFalse(recipients.contains { $0.id == Self.mara || $0.title.contains(Self.mara) }, "an aci leaked")
        XCTAssertNil(recipients.first { $0.id == ids["mara"] }?.groupMembers, "a 1:1 chat reads as a group")
    }

    func testSendRunsTheSingleSendPipelineAndMovesTheChatToTheTop() async throws {
        let (shell, ids) = try shell()
        defer { shell.remove() }
        try await serveMaraKeys(on: shell)
        shell.fixture.server.on("PUT /v1/messages/\(Self.mara)", RouteResponse(status: 200, body: Data("{}".utf8)))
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
        let base = shell.fixture.directory.appendingPathComponent("camera", isDirectory: true)
        let capture = try CameraCaptureStore(base: base).write(UITestCameraFixture.photo)
        let mara = try XCTUnwrap(ids["mara"])

        let result = try await seams.send(
            CameraSendRequest(
                capture: capture, caption: "hi", conversationIDs: [mara], myStory: false, viewOnce: false, hd: false
            )
        )

        XCTAssertFalse(result.storyFailed)
        XCTAssertEqual(shell.fixture.server.requests("POST /v1/attachments/upload-url").count, 1, "one upload")
        XCTAssertEqual(shell.fixture.server.requests("PUT /v1/messages/\(Self.mara)").count, 1, "one message")
        let entries = try ConversationStore(database: shell.fixture.database).snapshot(ChatListQuery()).entries
        XCTAssertEqual(entries.first?.id, mara, "the picked chat did not move to the top")
        XCTAssertEqual(entries.first?.latestBody, "hi")
        XCTAssertEqual(entries.first?.outgoingTick, .sent, "the moved chat's tick is not sent")
    }

    func testAFailedMyStoryPostKeepsTheCaptureFile() async throws {
        let (shell, _) = try shell()
        defer { shell.remove() }
        try await serveMaraKeys(on: shell)
        shell.fixture.server.on("PUT /v1/messages/\(Self.mara)", RouteResponse(status: 500, body: Data("{}".utf8)))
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
        let base = shell.fixture.directory.appendingPathComponent("camera", isDirectory: true)
        let store = CameraCaptureStore(base: base)
        let capture = try store.write(UITestCameraFixture.photo)
        let result = try await seams.send(
            CameraSendRequest(
                capture: capture, caption: nil, conversationIDs: [], myStory: true, viewOnce: false, hd: false
            )
        )
        XCTAssertTrue(result.storyFailed, "the seam dropped the failed My story post")
        let model = CameraSendModel(
            destination: .chatList, capture: capture, seams: seams, store: store, onBack: {}, onClose: {}, onSend: {}
        )
        await model.start()
        model.toggleMyStory()

        model.send()
        await model.sendTask?.value

        XCTAssertGreaterThan(
            shell.fixture.server.requests("PUT /v1/messages/\(Self.mara)").count, 0, "the story was never posted"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: capture.fileURL.path),
            "a failed My story post deleted the capture"
        )
    }

    func testCameraPostsAfterFiveStoriesAppearInMyStory() async throws {
        let (shell, _) = try shell()
        defer { shell.remove() }
        try await serveMaraKeys(on: shell)
        let route = "PUT /v1/messages/\(Self.mara)"
        shell.fixture.server.on(route, RouteResponse(status: 200, body: Data("{}".utf8)))
        let store = StoryStore(database: shell.fixture.database)
        for index in 1 ... 5 {
            try store.recordOwnPost(NewOwnStory(kind: .text, body: "Story \(index)"), at: AppEnvironment.storyNow())
        }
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
        let capture = CameraCapture(fileURL: shell.fixture.directory, data: UITestCameraFixture.photo)

        let result = try await seams.send(
            CameraSendRequest(
                capture: capture, caption: "Photo six", conversationIDs: [], myStory: true, viewOnce: false, hd: false
            )
        )

        XCTAssertFalse(result.storyFailed)
        XCTAssertEqual(shell.fixture.server.requests(route).count, 1)
        let stories = try store.ownStories()
        XCTAssertEqual(stories.count, 6)
        XCTAssertEqual(stories.last?.kind, .photo)
        XCTAssertEqual(stories.last?.caption, "Photo six")
        XCTAssertNotNil(stories.last?.preview)
    }

    func testTheAccountIsReadOnlyWhenSendBuildsTheSender() async throws {
        let (shell, _) = try shell()
        defer { shell.remove() }
        let reads = CredentialReads()
        let seams = shell.environment.makeCameraSendSeams(hdDefaults: MemoryHDDefaultMemo()) { reads.read() }

        _ = try await seams.recipients()
        XCTAssertEqual(reads.count, 0, "opening the review read the account")

        let capture = CameraCapture(fileURL: shell.fixture.directory, data: Data([1]))
        do {
            _ = try await seams.send(
                CameraSendRequest(
                    capture: capture, caption: nil, conversationIDs: ["x"], myStory: false, viewOnce: false, hd: false
                )
            )
            XCTFail("a send went out without an account")
        } catch {
            XCTAssertEqual(error as? CameraSendFailure, .unavailable)
        }
        XCTAssertEqual(reads.count, 1, "Send did not read the account")
        XCTAssertFalse(reads.readOnMain, "Resolving the account must not block camera dismissal on the main thread")
    }

    func testWithoutAnAccountSendRefuses() async throws {
        let (shell, _) = try shell()
        defer { shell.remove() }
        let sender = CameraCaptureSender(resolve: nil, makeGroups: { try GroupStore(database: shell.fixture.database) })
        let capture = CameraCapture(fileURL: shell.fixture.directory, data: Data([1]))

        do {
            _ = try await sender.send(
                CameraSendRequest(
                    capture: capture, caption: nil, conversationIDs: ["x"], myStory: false, viewOnce: false, hd: false
                )
            )
            XCTFail("a send went out without an account")
        } catch {
            XCTAssertEqual(error as? CameraSendFailure, .unavailable)
        }
    }

    func testTheCaptureIsSentAsASourceOfItsKind() {
        let url = URL(fileURLWithPath: "/tmp/capture")
        let photo = CameraCaptureSender.source(CameraCapture(fileURL: url, data: Data([1])), viewOnce: false)
        XCTAssertEqual(photo.contentType, "image/jpeg")
        XCTAssertNil(photo.fileName)
        XCTAssertEqual(photo.content, .data(Data([1])))
        let clip = CameraCaptureSender.source(
            CameraCapture(fileURL: url, data: Data(), kind: .video(seconds: 12)), viewOnce: false
        )
        XCTAssertEqual(clip.contentType, "video/quicktime")
        XCTAssertEqual(clip.content, .file(url))
    }

    /// MSGR-31.15-IOS: the review's View once toggle reaches the attachment source as it was set — off stays an
    /// ordinary capture, on is view once (never the old hardcoded `false`).
    func testTheReviewsViewOnceToggleReachesTheSource() {
        let capture = CameraCapture(fileURL: URL(fileURLWithPath: "/tmp/capture"), data: Data([1]))
        XCTAssertFalse(CameraCaptureSender.source(capture, viewOnce: false).viewOnce)
        XCTAssertTrue(CameraCaptureSender.source(capture, viewOnce: true).viewOnce)
    }

    /// MSGR-31.8-IOS: the production seams carry the ON-DEVICE detector — real Vision over the two-face fixture finds
    /// two faces — so Blur faces cannot silently do nothing behind the seam's own default; and only the DEBUG UI-test
    /// argument swaps it (an absent argument, or a launch that is not a UI-test launch, keeps `live`).
    func testTheProductionSeamsDetectTheTwoFaceFixtureOnTheDevice() async throws {
        let (shell, _) = try shell()
        defer { shell.remove() }
        let seams = shell.environment.makeCameraSendSeams(hdDefaults: MemoryHDDefaultMemo()) { nil }

        let faces = try await seams.detectFaces(AppShellTwoFaceFixture.data())

        XCTAssertEqual(faces.count, 2, "the production detector did not find the two faces: \(faces)")
        XCTAssertNotEqual(faces, UITestCameraFaces.two, "the scripted faces reached a production seam")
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
}

/// Counts how often the seams asked for the account (always answering none).
private final class CredentialReads: @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    private var mainThreadRead = false

    var readOnMain: Bool {
        lock.withLock { mainThreadRead }
    }

    var count: Int {
        lock.withLock { reads }
    }

    func read() -> DeviceCredential? {
        lock.withLock {
            reads += 1
            mainThreadRead = Thread.isMainThread
        }
        return nil
    }
}
