import Foundation
@testable import MsgrConversationFeature
import XCTest

/// MSGR-11.202-IOS: the MSGR-29.2-IOS review nits on the flow — a background failure is reported next to the header
/// (never in the message list's interaction row), repeated Remove taps queue one removal, and a pending removal says
/// it is removing. Every wait is on the fake's recorded call or the model's observed change, bounded.
extension ConversationChatBackgroundTests {
    func testABackgroundWriteFailureShowsNextToTheHeaderNotInTheList() async throws {
        let model = try await openConversation()
        messaging.failNextSetChatBackground()

        await model.loadChatBackground { try Self.file(Self.photo) }.value
        await waitUntil("the write failure is reported") { model.chatBackgroundFailed }

        XCTAssertFalse(model.interactionFailed, "the background failure fed the message-list failure row")
        XCTAssertFalse(model.isChatBackgroundLoading)
    }

    func testARemovalWriteFailureShowsNextToTheHeader() async throws {
        let model = try await openConversation()
        messaging.failNextSetChatBackground()

        model.removeChatBackground()
        await waitUntil("the removal failure is reported") { model.chatBackgroundFailed }

        XCTAssertFalse(model.interactionFailed, "the background failure fed the message-list failure row")
    }

    /// A background action clears its own previous failure and, as before MSGR-11.202-IOS, the message list's
    /// interaction failure too.
    func testANewBackgroundActionClearsBothFailures() async throws {
        let model = try await openConversation()
        messaging.failNextSetChatBackground()
        await model.loadChatBackground { try Self.file(Self.photo) }.value
        await waitUntil("the write failure is reported") { model.chatBackgroundFailed }
        model.interactionFailed = true

        model.removeChatBackground()

        XCTAssertFalse(model.chatBackgroundFailed, "a new background action kept the previous failure")
        XCTAssertFalse(model.interactionFailed, "a background action left the interaction failure up")
        await waitForRemoval()
    }

    /// The failure line lasts no longer than the interaction-failure row it replaced: the next ordinary interaction
    /// clears it, as it clears `interactionFailed`.
    func testTheNextInteractionClearsABackgroundFailure() async throws {
        let model = try await openConversation()
        messaging.failNextSetChatBackground()
        await model.loadChatBackground { try Self.file(Self.photo) }.value
        await waitUntil("the write failure is reported") { model.chatBackgroundFailed }
        let row = try XCTUnwrap(model.rows.first { $0.kind != .system })

        model.react(messageID: row.id, emoji: "👍")
        XCTAssertFalse(model.chatBackgroundFailed, "a reaction left the background failure up")

        await model.loadChatBackground { try Self.file(Self.photo) }.value
        messaging.failNextSetChatBackground()
        await model.loadChatBackground { try Self.file(Self.photo) }.value
        await waitUntil("the second write failure is reported") { model.chatBackgroundFailed }

        model.deleteForMe(messageID: row.id)
        XCTAssertFalse(model.chatBackgroundFailed, "Delete for me left the background failure up")
    }

    func testRepeatedRemoveWhileAPhotoWriteIsPendingEnqueuesOneNilWrite() async throws {
        let id = ConversationFixture.conversationID
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        await messaging.chatBackgroundWriteGate.hold(Self.photo, until: held)
        let model = try await openConversation()
        let inFlight = model.loadChatBackground { try Self.file(Self.photo) }
        await waitForCalls("the photo write is in flight") {
            $0.contains(.setChatBackground(conversationID: id, imageData: Self.photo))
        }

        model.removeChatBackground()
        model.removeChatBackground()
        model.removeChatBackground()
        release.finish()
        await inFlight.value
        await waitForRemoval()
        await waitUntil("every queued write finishes") { !model.isChatBackgroundLoading }

        XCTAssertEqual(
            messaging.calls.filter { $0 == .setChatBackground(conversationID: id, imageData: nil) }.count,
            1,
            "each repeated Remove queued its own database write"
        )
    }

    func testRemoveAfterAFinishedRemovalWritesAgain() async throws {
        let id = ConversationFixture.conversationID
        let model = try await openConversation()
        model.removeChatBackground()
        await waitUntil("the first removal finishes") { !model.isChatBackgroundLoading }

        model.removeChatBackground()
        XCTAssertTrue(model.isChatBackgroundLoading, "a removal after the first one finished was dropped")
        await waitUntil("the second removal finishes") { !model.isChatBackgroundLoading }

        XCTAssertEqual(
            messaging.calls.filter { $0 == .setChatBackground(conversationID: id, imageData: nil) }.count,
            2,
            "a removal after the first one finished never reached storage"
        )
    }

    func testAPendingRemovalReportsRemovingNotApplying() async throws {
        let id = ConversationFixture.conversationID
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        await messaging.chatBackgroundWriteGate.hold(Self.photo, until: held)
        let model = try await openConversation()
        let inFlight = model.loadChatBackground { try Self.file(Self.photo) }
        await waitForCalls("the photo write is in flight") {
            $0.contains(.setChatBackground(conversationID: id, imageData: Self.photo))
        }
        XCTAssertTrue(model.isChatBackgroundLoading)
        XCTAssertFalse(model.isChatBackgroundRemoving, "a pending photo reported a removal")

        model.removeChatBackground()

        XCTAssertTrue(model.isChatBackgroundRemoving, "a removal queued behind the photo still reads as applying")
        model.stop()
        let reopened = try await openConversation()
        XCTAssertTrue(reopened.isChatBackgroundRemoving, "the reopened screen lost the pending removal's label")

        release.finish()
        await inFlight.value
        await waitUntil("the removal finishes") { !reopened.isChatBackgroundLoading }
        XCTAssertFalse(reopened.isChatBackgroundRemoving)
    }

    func testANewerPhotoAfterRemoveReportsApplying() async throws {
        let model = try await openConversation()
        let (pending, finish) = try await holdPicker(on: model)
        model.removeChatBackground()
        XCTAssertTrue(model.isChatBackgroundRemoving)

        let (newer, finishNewer) = try await holdPicker(on: model)

        XCTAssertFalse(model.isChatBackgroundRemoving, "the latest action is a photo, not the earlier removal")
        finish.resume(returning: nil)
        finishNewer.resume(returning: nil)
        await pending.value
        await newer.value
    }

    func testTheProgressLabelNamesThePendingAction() {
        XCTAssertEqual(ConversationPresenter.chatBackgroundProgressText(removing: false), "Applying chat background…")
        XCTAssertEqual(ConversationPresenter.chatBackgroundProgressText(removing: true), "Removing chat background…")
        XCTAssertEqual(
            ConversationPresenter.chatBackgroundFailedText,
            "Couldn't change the chat background. Try again."
        )
        XCTAssertEqual(
            ConversationPresenter.chatBackgroundFailedAnnouncement(previous: false, current: true),
            ConversationPresenter.chatBackgroundFailedText
        )
        XCTAssertNil(ConversationPresenter.chatBackgroundFailedAnnouncement(previous: true, current: true))
        XCTAssertNil(ConversationPresenter.chatBackgroundFailedAnnouncement(previous: true, current: false))
    }
}
