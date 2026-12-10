import Foundation
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.17-IOS: the viewer on the account's own row (`StoryStore.ownRowID`) plays the own stories oldest first from
/// the first — the order a recipient sees them — writes no viewed state, and never sends: no reply, no reaction, no Go
/// to chat. Received stories next to them are never mixed in.
@MainActor
final class StoryViewerOwnModelTests: XCTestCase {
    private var rig: StoryViewerRig?

    override func setUp() async throws {
        rig = try StoryViewerRig()
    }

    override func tearDown() async throws {
        rig?.close()
        rig = nil
    }

    private func ownViewer(
        _ rig: StoryViewerRig, onDismiss: @escaping @MainActor () -> Void = {}
    ) async -> StoryViewerModel {
        let database = rig.database
        let clock = rig.clock
        let model = StoryViewerModel(
            rows: [StoryViewerModel.Row(id: StoryStore.ownRowID, name: "My story", initials: "RO", tintIndex: 0)],
            startRow: 0, makeStore: { StoryStore(database: database, now: { clock.value }) },
            now: { clock.value }, seams: rig.seams.seams, onDismiss: onDismiss
        )
        model.start()
        await rig.settle(model)
        return model
    }

    private func post(_ rig: StoryViewerRig, _ body: String, at timestamp: Int64) throws {
        try rig.store.recordOwnPost(
            NewOwnStory(kind: .text, body: body, background: "#1F5F8B", font: "display"), at: timestamp
        )
    }

    func testOwnRowsStartAtFirstStoryAndPlayInRecipientOrder() async throws {
        let rig = try XCTUnwrap(rig)
        try post(rig, "First story", at: rig.clock.value)
        try post(rig, "Second story", at: rig.clock.value + 60000)
        rig.clock.advance(60000)

        var dismissed = false
        let model = await ownViewer(rig) { dismissed = true }
        XCTAssertTrue(model.isOwn)
        XCTAssertEqual(model.items.map(\.body), ["First story", "Second story"])
        XCTAssertEqual(model.index, 0, "own playback starts at the first story")
        XCTAssertEqual(model.current?.body, "First story")

        model.next()
        XCTAssertEqual(model.current?.body, "Second story")
        model.next()
        XCTAssertTrue(dismissed, "after the last own story the viewer closes; no received row follows")
    }

    func testSixthOwnStoryPlaysItsStoredPhoto() async throws {
        let rig = try XCTUnwrap(rig)
        let now = rig.clock.value
        for index in 1 ... 5 {
            try post(rig, "Story \(index)", at: now)
        }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/gps-exif.jpg")
        let preview = try Data(contentsOf: fixture)
        try rig.store.recordOwnPost(NewOwnStory(kind: .photo, caption: "Beach", preview: preview), at: now)

        let model = await ownViewer(rig)
        XCTAssertEqual(model.items.count, 6)
        for _ in 1 ... 5 {
            model.next()
        }
        await model.mediaLoad?.value

        let photo = try XCTUnwrap(model.current)
        XCTAssertEqual(model.kind(of: photo), .photo)
        XCTAssertEqual(model.media, .localPhoto(preview))
        XCTAssertNotNil(StoryPhotoDecoder.decode(preview))
        XCTAssertEqual(photo.caption, "Beach")
        XCTAssertNil(photo.body, "An own photo must not display its caption as a text story")
    }

    func testOwnPlaybackOffersNoReplyReactionOrChatAndWritesNoViewedState() async throws {
        let rig = try XCTUnwrap(rig)
        try post(rig, "Mine", at: rig.clock.value)
        let model = await ownViewer(rig)
        XCTAssertNil(model.viewedWrite, "nothing marked viewed")

        model.replyText = "hello me"
        await model.sendReply()
        await model.react(StoryViewerModel.reactions[0])
        model.goToChat()

        XCTAssertTrue(rig.seams.sends.isEmpty, "nothing is ever sent to yourself")
        XCTAssertTrue(rig.seams.openedChats.isEmpty)
        XCTAssertFalse(model.isDismissed, "Go to chat does nothing on your own story")
        XCTAssertEqual(model.replyText, "hello me")
    }

    func testAReceivedRowIsNotOwn() async throws {
        let rig = try XCTUnwrap(rig)
        let model = try await rig.viewer(at: "Mara Okafor")
        XCTAssertFalse(model.isOwn)
    }
}
