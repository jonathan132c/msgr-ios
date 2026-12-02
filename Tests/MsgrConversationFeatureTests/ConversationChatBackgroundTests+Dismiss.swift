import Foundation
@testable import MsgrConversationFeature
import XCTest

/// MSGR-29.3-IOS: a genuine background failure's line under the header is dismissed by its own button
/// (`dismissChatBackgroundFailure`), which only clears the line — it writes nothing — the dismissed failure is not
/// shown again by the next screen, and the background flow stays usable afterwards. Failures are injected through the
/// recording fake's one-shot `failNextSetChatBackground`; every wait is on the fake's recorded call or the model's
/// observed change, bounded.
extension ConversationChatBackgroundTests {
    func testTheFailureLineDismissActionClearsTheFailureAndWritesNothing() async throws {
        let model = try await showWriteFailure()
        let callsBefore = messaging.calls

        model.dismissChatBackgroundFailure()

        XCTAssertFalse(model.chatBackgroundFailed, "the dismiss button left the failure line up")
        XCTAssertFalse(model.isChatBackgroundLoading, "dismissing started a background change")
        XCTAssertEqual(messaging.calls, callsBefore, "dismissing the failure reached the messaging seam")
    }

    func testADismissedFailureIsNotShownAgainByTheNextScreen() async throws {
        let first = try await openConversation()
        let (pending, finish) = try await holdPicker(on: first)
        first.stop()
        finish.resume(returning: nil)
        await pending.value
        let reopened = try await openConversation()
        XCTAssertTrue(reopened.chatBackgroundFailed, "the failure while closed was not shown on reopening")

        reopened.dismissChatBackgroundFailure()
        reopened.stop()
        let next = try await openConversation()

        XCTAssertFalse(next.chatBackgroundFailed, "the dismissed failure was presented again")
    }

    func testAfterDismissingTheFailureRemoveStillReachesTheSeam() async throws {
        let model = try await showWriteFailure()
        model.dismissChatBackgroundFailure()

        model.removeChatBackground()

        await waitForRemoval()
        await waitUntil("the removal finishes") { !model.isChatBackgroundLoading }
        XCTAssertFalse(model.chatBackgroundFailed, "the removal after the dismissal failed")
    }

    func testAfterDismissingTheFailureANewPhotoIsApplied() async throws {
        let model = try await showWriteFailure()
        model.dismissChatBackgroundFailure()
        let id = ConversationFixture.conversationID
        let newerPhoto = Data([0xFF, 0xD8, 0x01, 0xFF, 0xD9])

        await model.loadChatBackground { try Self.file(newerPhoto) }.value

        await waitForCalls("the new photo reaches the seam") {
            $0.contains(.setChatBackground(conversationID: id, imageData: newerPhoto))
        }
        XCTAssertFalse(model.chatBackgroundFailed, "the pick after the dismissal failed")
        XCTAssertFalse(model.isChatBackgroundLoading)
    }

    func testTheDismissButtonCopy() {
        XCTAssertEqual(ConversationPresenter.chatBackgroundFailedDismissTitle, "Dismiss")
        XCTAssertEqual(
            ConversationPresenter.chatBackgroundFailedDismissLabel,
            "Dismiss the chat background failure"
        )
    }
}

private extension ConversationChatBackgroundTests {
    /// Opens the conversation and shows the failure of a picked photo whose write threw.
    func showWriteFailure() async throws -> ConversationModel {
        let model = try await openConversation()
        messaging.failNextSetChatBackground()
        await model.loadChatBackground { try Self.file(Self.photo) }.value
        await waitUntil("the write failure is shown under the header") { model.chatBackgroundFailed }
        return model
    }
}
