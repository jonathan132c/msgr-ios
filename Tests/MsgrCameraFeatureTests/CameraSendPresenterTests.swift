@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.14-IOS: every string of the review-and-send screen, as design/msgr/CameraSend.dc.html and the ticket spell
/// it.
final class CameraSendPresenterTests: XCTestCase {
    func testTheArtboardsCopy() {
        XCTAssertEqual(CameraSendPresenter.backLabel, "Retake")
        XCTAssertEqual(CameraSendPresenter.messagePlaceholder, "Add a message…")
        XCTAssertEqual(CameraSendPresenter.sheetTitle, "Send to")
        XCTAssertEqual(CameraSendPresenter.locationNote, "Location data is removed")
        XCTAssertEqual(CameraSendPresenter.searchPlaceholder, "Search chats and contacts")
        XCTAssertEqual(CameraSendPresenter.myStoryTitle, "My story")
        XCTAssertEqual(CameraSendPresenter.myStorySubtitle, "Visible for 24 hours")
        XCTAssertEqual(CameraSendPresenter.myStoryInitials, "ME")
    }

    func testSendLabel() {
        XCTAssertEqual(CameraSendPresenter.sendLabel(count: 0), "Choose who to send to")
        XCTAssertEqual(CameraSendPresenter.sendLabel(count: 1), "Send to 1")
        XCTAssertEqual(CameraSendPresenter.sendLabel(count: 2), "Send to 2")
    }

    func testRowSubtitles() {
        XCTAssertEqual(CameraSendPresenter.subtitle(for: CameraSendRecipient(id: "a", title: "Mara")), "Chat")
        XCTAssertEqual(
            CameraSendPresenter.subtitle(for: CameraSendRecipient(id: "b", title: "Union", groupMembers: 248)),
            "Group · 248 members"
        )
        XCTAssertEqual(CameraSendPresenter.groupSubtitle(members: 1), "Group · 1 member")
    }

    func testTheDiscardQuestionNamesTheCapture() {
        XCTAssertEqual(CameraSendPresenter.discardTitle(kind: .photo), "Discard photo?")
        XCTAssertEqual(CameraSendPresenter.discardTitle(kind: .video), "Discard video?")
        XCTAssertEqual(CameraSendPresenter.discard, "Discard")
        XCTAssertEqual(CameraSendPresenter.keepEditing, "Keep editing")
    }

    /// The clip's player is configured from the same value VoiceOver reads: muted, looping.
    func testTheClipPlaysMutedInALoop() {
        XCTAssertTrue(CameraReviewPlayback.review.isMuted)
        XCTAssertTrue(CameraReviewPlayback.review.loops)
        XCTAssertEqual(CameraReviewPlayback.review.accessibilityValue, "muted, looping")
        XCTAssertEqual(CameraReviewPlayback(isMuted: false, loops: true).accessibilityValue, "")
    }

    func testCaptureKindContentTypes() {
        XCTAssertEqual(CameraCaptureKind.photo.contentType, "image/jpeg")
        XCTAssertEqual(CameraCaptureKind.video.contentType, "video/quicktime")
    }

    /// MSGR-11.223-IOS: a failed recipients read says so and offers Retry.
    func testTheRecipientsErrorCopy() {
        XCTAssertEqual(CameraSendPresenter.recipientsUnavailable, "Couldn't load your chats.")
        XCTAssertEqual(CameraSendPresenter.recipientsRetry, "Retry")
    }
}
