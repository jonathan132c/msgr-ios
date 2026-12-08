import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.10-IOS: one camera, three destinations. A conversation entry reads no recipients, shows no Send to sheet,
/// its button reads "Send" and Send posts to that chat only; a Stories entry starts with My story checked and "Send to
/// 1", and View once there unchecks My story and disables Send until a chat is picked; the chat list is unchanged.
@MainActor
final class CameraSendDestinationModelTests: XCTestCase {
    private var base: URL?

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    private static let recipients = [
        CameraSendRecipient(id: "c-mara", title: "Mara Okafor"),
        CameraSendRecipient(id: "c-dad", title: "Dad"),
    ]

    private struct Harness {
        let model: CameraSendModel
        let seams: RecordingSendSeams
        let events: EventLog
        let store: CameraCaptureStore
    }

    private func harness(_ destination: CameraSendDestination) async throws -> Harness {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let capture = try store.write(Data("capture".utf8))
        let seams = RecordingSendSeams(recipients: Self.recipients)
        let events = EventLog()
        let model = CameraSendModel(
            destination: destination, capture: capture, seams: seams.seams, store: store,
            onBack: { events.append("back") }, onClose: { events.append("close") }, onSend: { events.append("send") }
        )
        await model.start()
        return Harness(model: model, seams: seams, events: events, store: store)
    }

    // MARK: AC1: a conversation

    func testAConversationEntryHasNoSheetReadsSendAndCanSendAtOnce() async throws {
        let harness = try await harness(.conversation(id: "c-dad"))
        let (model, seams) = (harness.model, harness.seams)

        XCTAssertFalse(model.destination.showsSendToSheet, "a conversation entry shows the Send to sheet")
        XCTAssertEqual(seams.recipientReads, 0, "a conversation entry read the recipients")
        XCTAssertEqual(model.sendLabel, "Send")
        XCTAssertTrue(model.canSend, "Send is disabled although the chat is fixed")
        XCTAssertFalse(model.myStoryChecked, "a conversation entry preselected My story")
    }

    func testAConversationSendPostsToThatChatOnlyAndCloses() async throws {
        let harness = try await harness(.conversation(id: "c-dad"))
        let (model, seams) = (harness.model, harness.seams)
        let (events, store) = (harness.events, harness.store)
        model.toggleViewOnce()
        model.toggleHD()
        model.caption = " hello "

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(events.entries, ["send", "close"], "Send did not hand off, then close back to the chat")
        XCTAssertEqual(seams.sent.count, 1, "not exactly one request")
        let request = try XCTUnwrap(seams.sent.first)
        XCTAssertEqual(request.conversationIDs, ["c-dad"], "Send went beyond the conversation it was opened from")
        XCTAssertFalse(request.myStory)
        XCTAssertTrue(request.viewOnce, "View once did not ride the conversation send")
        XCTAssertTrue(request.hd, "HD did not ride the conversation send")
        XCTAssertEqual(request.caption, "hello")
        XCTAssertEqual(captureFiles(in: store), [], "the capture outlived its send")
    }

    // MARK: AC2: the Stories tab

    func testAStoriesEntryStartsWithMyStoryCheckedAndSendToOne() async throws {
        let harness = try await harness(.stories)
        let (model, seams) = (harness.model, harness.seams)

        XCTAssertTrue(model.destination.showsSendToSheet)
        XCTAssertEqual(seams.recipientReads, 1, "the Stories entry did not list the chats")
        XCTAssertTrue(model.myStoryChecked, "My story is not preselected")
        XCTAssertEqual(model.pickedCount, 1)
        XCTAssertEqual(model.sendLabel, "Send to 1")
        XCTAssertTrue(model.canSend)
    }

    func testAStoriesSendPostsOneStoryAndNoChat() async throws {
        let harness = try await harness(.stories)
        let (model, seams) = (harness.model, harness.seams)
        let events = harness.events

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(events.entries, ["send", "close"])
        let request = try XCTUnwrap(seams.sent.first)
        XCTAssertEqual(seams.sent.count, 1)
        XCTAssertTrue(request.myStory, "the Stories entry did not post to My story")
        XCTAssertEqual(request.conversationIDs, [], "the Stories entry sent to a chat nobody picked")
    }

    // MARK: AC3: View once in the Stories entry

    func testViewOnceInTheStoriesEntryUnchecksMyStoryAndDisablesSendUntilAChatIsPicked() async throws {
        let model = try await harness(.stories).model

        model.toggleViewOnce()

        XCTAssertFalse(model.myStoryChecked, "the preselected My story still reads checked under View once")
        XCTAssertFalse(model.isMyStoryAvailable, "My story is not greyed out")
        XCTAssertEqual(CameraSendStyle.rowOpacity(available: model.isMyStoryAvailable), 0.45)
        XCTAssertEqual(model.pickedCount, 0)
        XCTAssertFalse(model.canSend, "Send is enabled with nobody to send to")
        model.toggleMyStory()
        XCTAssertFalse(model.myStoryChecked, "a tap picked My story under View once")

        model.toggle(Self.recipients[0])

        XCTAssertTrue(model.canSend, "picking a chat did not enable Send")
        XCTAssertEqual(model.sendLabel, "Send to 1")
    }

    // MARK: The chat list is unchanged

    func testAChatListEntryStartsWithNothingPickedAndTheFullSheet() async throws {
        let harness = try await harness(.chatList)
        let (model, seams) = (harness.model, harness.seams)

        XCTAssertTrue(model.destination.showsSendToSheet)
        XCTAssertEqual(seams.recipientReads, 1)
        XCTAssertFalse(model.myStoryChecked)
        XCTAssertEqual(model.sendLabel, "Choose who to send to")
        XCTAssertFalse(model.canSend)
    }

    func testTheSendOnlyLabel() {
        XCTAssertEqual(CameraSendPresenter.sendOnlyLabel, "Send")
    }
}
