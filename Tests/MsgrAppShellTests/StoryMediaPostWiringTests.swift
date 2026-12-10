import AVFoundation
import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrCore
@testable import MsgrProtocol
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.9-IOS: a photo / video story through the PRODUCTION seam (`AppEnvironment.makeStoryComposeSeams` →
/// `StoryPostSender`'s media branch) over the stubbed relay and object store, driven by the production
/// `StoryComposerModel`: one upload, then the audience's own story send path — My story, a custom list or a group.
@MainActor
final class StoryMediaPostWiringTests: XCTestCase {
    private var authorKeys: ShellFixture?
    private static let mara = StoriesFixture.mara
    private static let objectID = "7d0c7d6e-6a49-4f3b-9b6f-0d1e2f3a4b5c"

    override func tearDown() async throws {
        authorKeys?.remove()
    }

    private var maraRoute: String {
        "PUT /v1/messages/\(Self.mara)"
    }

    private var groupRoute: String {
        "PUT /v1/groups/\(StoriesFixture.group)/messages"
    }

    private let uploadRoute = "POST /v1/attachments/upload-url"
    private var objectRoute: String {
        "PUT /objects/\(Self.objectID)"
    }

    /// An accepted 1:1 with Mara, Tenants Union (Mara its other member) and a custom list holding Mara.
    private func shell() throws -> StoryViewerShell {
        try StoryViewerShell { database in
            _ = try ConversationStore(database: database).openOrCreateDirectConversation(aci: Self.mara)
            _ = try GroupStore(database: database).save(GroupRecord(
                id: StoriesFixture.group, key: Data(repeating: 7, count: 32), revision: 1, name: "Tenants Union",
                members: [GroupMember(aci: Self.mara, role: .member)]
            ))
            _ = try StoryListStore(database: database).createList(name: "Close friends", acis: [Self.mara])
        }
    }

    /// Mara's real prekeys, the upload-url / object routes and accepting relay routes.
    private func serve(_ shell: StoryViewerShell, objectStatus: Int = 200) async throws {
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
        let server = shell.fixture.server
        let encoded = try MsgrWire.makeEncoder().encode(bundle)
        server.on("GET /v1/keys/\(Self.mara)/*", RouteResponse(status: 200, body: encoded))
        server.on(
            uploadRoute,
            .json(
                200,
                #"{"attachmentId":"\#(Self.objectID)","uploadUrl":"https://\#(server.host)/objects/\#(Self.objectID)","#
                    + #""uploadHeaders":{}}"#
            )
        )
        server.on(objectRoute, RouteResponse(status: objectStatus, body: Data()))
        server.on(maraRoute, RouteResponse(status: 200, body: Data("{}".utf8)))
        server.on(groupRoute, RouteResponse(status: 200, body: Data("{}".utf8)))
    }

    private func composer(_ shell: StoryViewerShell, closed: @escaping @MainActor () -> Void) -> StoryComposerModel {
        StoryComposerModel(
            seams: shell.environment.makeStoryComposeSeams(
                credential: shell.fixture.credential, client: shell.fixture.server.client
            ),
            initialTab: .video,
            onClose: closed
        )
    }

    /// Picks a real 12 s-claimed movie: the production sender re-muxes it without metadata before the upload.
    private func pickClip(_ model: StoryComposerModel) async throws {
        let clip = try await StoryMovieFixture.movie()
        XCTAssertTrue(model.pick(StoryMedia(
            kind: .video, content: .data(clip), contentType: "video/mp4", durationMilliseconds: 12000
        )))
    }

    private func oneToOneTypes(_ shell: StoryViewerShell) throws -> [String] {
        try shell.fixture.server.requests(maraRoute).flatMap {
            try MsgrWire.makeDecoder().decode(OutgoingMessageBatch.self, from: XCTUnwrap($0.httpBody)).messages
                .map(\.type)
        }
    }

    func testAMyStoryMediaPostUploadsOnceThenSendsOneStoryBatch() async throws {
        let shell = try shell()
        defer { shell.remove() }
        try await serve(shell)
        var closed = false
        let model = composer(shell) { closed = true }
        try await pickClip(model)
        model.updateCaption("Moving day")

        await model.post()

        XCTAssertTrue(closed, "success dismisses the composer")
        XCTAssertFalse(model.postFailed)
        XCTAssertEqual(shell.fixture.server.requests(uploadRoute).count, 1, "one upload-url")
        XCTAssertEqual(shell.fixture.server.requests(objectRoute).count, 1, "one object PUT")
        XCTAssertEqual(try oneToOneTypes(shell), ["story"])
        XCTAssertTrue(shell.fixture.server.requests(groupRoute).isEmpty)
        let store = StoryStore(database: shell.fixture.database)
        let posted = try XCTUnwrap(store.ownStories().last)
        XCTAssertEqual(posted.kind, .video)
        XCTAssertNotNil(posted.preview, "Your story card needs a frame from the actual posted video")
        let item = try XCTUnwrap(store.viewerItems(rowID: StoryStore.ownRowID).last)
        XCTAssertEqual(StoryViewerPresenter.kind(of: item), .video, "The viewer must play the video as media")
        let viewer = shell.environment.makeStoryViewerSeams(credential: shell.fixture.credential)
        let url = try await viewer.loadOwnVideo(posted.id)
        defer { viewer.releaseMedia(url) }
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertTrue(shell.fixture.server.requests("GET /v1/attachments/\(Self.objectID)/download-url").isEmpty)
        let saved = try XCTUnwrap(store.ownVideo(id: posted.id))
        XCTAssertTrue(try store.referencedLocalFileIDs().contains(saved.file.fileID))
        try store.deleteExpired(now: posted.expiresAt)
        XCTAssertNil(try store.ownVideo(id: posted.id))
        XCTAssertFalse(try store.referencedLocalFileIDs().contains(saved.file.fileID))
    }

    func testACustomListMediaPostReachesItsMember() async throws {
        let shell = try shell()
        defer { shell.remove() }
        try await serve(shell)
        let model = composer(shell) {}
        await model.loadLists()
        let list = try XCTUnwrap(model.lists.first)
        model.selectAudience(.list(id: list.id))
        try await pickClip(model)

        await model.post()

        XCTAssertFalse(model.postFailed)
        XCTAssertEqual(shell.fixture.server.requests(uploadRoute).count, 1)
        XCTAssertEqual(try oneToOneTypes(shell), ["story"])
    }

    func testALocalOnlyVideoCannotSucceedWhenItsStoryCannotBeSaved() async throws {
        let shell = try StoryViewerShell { _ in }
        defer { shell.remove() }
        var closed = false
        let model = composer(shell) { closed = true }
        try await pickClip(model)
        try disableStories(in: shell)

        await model.post()

        XCTAssertTrue(model.postFailed)
        XCTAssertFalse(closed)
        XCTAssertNotNil(model.pickedMedia)
        XCTAssertTrue(shell.fixture.server.requests(uploadRoute).isEmpty)
        XCTAssertTrue(try shell.store.ownStories().isEmpty)
    }

    func testAnAlreadyDeliveredVideoDoesNotRetryWhenItsLocalCopyCannotBeSaved() async throws {
        let shell = try shell()
        defer { shell.remove() }
        try await serve(shell)
        var closed = false
        let model = composer(shell) { closed = true }
        try await pickClip(model)
        try disableStories(in: shell)

        await model.post()

        XCTAssertTrue(closed)
        XCTAssertFalse(model.postFailed)
        XCTAssertEqual(try oneToOneTypes(shell), ["story"])
        XCTAssertTrue(try shell.store.ownStories().isEmpty)
    }

    private func disableStories(in shell: StoryViewerShell) throws {
        let preferences = PreferencesStore(database: shell.fixture.database)
        var settings = try preferences.read()
        settings.stories = false
        try preferences.write(settings)
    }

    func testAGroupMediaPostIsOneUploadAndOneStoryGroupSend() async throws {
        let shell = try shell()
        defer { shell.remove() }
        try await serve(shell)
        let model = composer(shell) {}
        await model.loadGroups()
        model.selectAudience(.group(id: StoriesFixture.group))
        try await pickClip(model)

        await model.post()

        XCTAssertFalse(model.postFailed)
        XCTAssertEqual(shell.fixture.server.requests(uploadRoute).count, 1)
        let sends = shell.fixture.server.requests(groupRoute)
        XCTAssertEqual(sends.count, 1)
        let batch = try MsgrWire.makeDecoder().decode(GroupMessageBatch.self, from: XCTUnwrap(sends.first?.httpBody))
        XCTAssertEqual(batch.messages.map(\.type), ["story"])
        XCTAssertFalse(try oneToOneTypes(shell).contains("story"), "a 1:1 story envelope left")
    }

    func testAFailedUploadKeepsTheMediaAndSendsNoStory() async throws {
        let shell = try shell()
        defer { shell.remove() }
        try await serve(shell, objectStatus: 500)
        var closed = false
        let model = composer(shell) { closed = true }
        try await pickClip(model)

        await model.post()

        XCTAssertFalse(closed)
        XCTAssertTrue(model.postFailed)
        XCTAssertNotNil(model.pickedMedia)
        XCTAssertTrue(try oneToOneTypes(shell).isEmpty)
    }

    func testTheComposersMediaBecomesANonViewOnceAttachmentSource() {
        let url = URL(fileURLWithPath: "/tmp/clip.mov")
        let source = StoryPostSender.attachmentSource(StoryMedia(
            kind: .video, content: .file(url), contentType: "video/quicktime", durationMilliseconds: 30000
        ))
        XCTAssertEqual(source.content, .file(url))
        XCTAssertEqual(source.contentType, "video/quicktime")
        XCTAssertEqual(source.durationMs, 30000)
        XCTAssertFalse(source.viewOnce)
        XCTAssertNil(source.fileName)
    }

    /// DEBUG UI-test recording of a media post, and the fixture picker's modes.
    func testTheUITestRecorderAndFixturePickerCoverMedia() throws {
        let media = StoryMedia(kind: .photo, content: .data(Data([1])), contentType: "image/jpeg")
        try UITestStoryPosts.post(
            StoryComposePayload(
                body: "", background: "#3E6B14", font: "display", link: nil, media: media, caption: "Hi"
            ),
            arguments: []
        )
        XCTAssertEqual(UITestStoryPosts.lastPosted, "photo|image/jpeg|none|Hi|my-story")

        XCTAssertNil(UITestStoryPickedMedia.source(mode: nil))
        XCTAssertNil(UITestStoryPickedMedia.source(mode: "nonsense"))
        let photo = try XCTUnwrap(UITestStoryPickedMedia.source(mode: "photo")?(.photo))
        XCTAssertEqual(photo.kind, .photo)
        for (mode, length) in [("video", Int64(12000)), ("video-30", 30000), ("video-too-long", 31000)] {
            let video = try XCTUnwrap(UITestStoryPickedMedia.source(mode: mode)?(.photo), mode)
            XCTAssertEqual(video.kind, .video, mode)
            XCTAssertEqual(video.durationMilliseconds, length, mode)
            if case let .file(url) = video.content {
                try? FileManager.default.removeItem(at: url)
            }
        }
        XCTAssertNil(
            UITestStoryPickedMedia.mode(arguments: [UITestStoryPickedMedia.argument, "photo"]),
            "only a UI-test launch replaces the picker"
        )
        XCTAssertEqual(
            UITestStoryPickedMedia.mode(arguments: [
                UITestLaunchMode.argument, "registered", UITestStoryPickedMedia.argument, "photo",
            ]),
            "photo"
        )
    }
}
