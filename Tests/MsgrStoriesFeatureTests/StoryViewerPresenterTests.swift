import Foundation
import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.12-IOS: the viewer's copy and accessibility text.
final class StoryViewerPresenterTests: XCTestCase {
    private func item(
        body: String? = nil, pointer: String? = nil, caption: String? = nil, link: String? = nil
    ) -> StoryViewerItem {
        StoryViewerItem(
            authorAci: "a", timestamp: 1, body: body, attachmentJSON: pointer, caption: caption, linkURL: link,
            expiresAt: 2
        )
    }

    func testSubtitleIsAgeThenPositionOfCount() {
        XCTAssertEqual(
            StoryViewerPresenter.subtitle(timestamp: 0, now: 2 * 3_600_000, index: 1, count: 3), "2 h ago · 2 of 3"
        )
        XCTAssertEqual(
            StoryViewerPresenter.subtitle(timestamp: 0, now: 60000, index: 0, count: 1), "1 min ago · 1 of 1"
        )
    }

    func testStageLabelIsTheTextOrPhotoOrVideoPlusTheCaption() {
        XCTAssertEqual(StoryViewerPresenter.stageLabel(item(body: "Hello", caption: "ignored")), "Hello")
        let photo = #"{"contentType":"image/jpeg"}"#
        let video = #"{"contentType":"Video/MP4"}"#
        XCTAssertEqual(StoryViewerPresenter.stageLabel(item(pointer: photo, caption: "Plot 14")), "Photo, Plot 14")
        XCTAssertEqual(StoryViewerPresenter.stageLabel(item(pointer: photo, caption: "  ")), "Photo")
        XCTAssertEqual(StoryViewerPresenter.stageLabel(item(pointer: video)), "Video")
        XCTAssertEqual(StoryViewerPresenter.kind(of: item(pointer: "not json")), .photo)
        XCTAssertEqual(StoryViewerPresenter.kind(of: item(body: "x")), .text)
    }

    /// MSGR-11.173-IOS: the stage is one element ignoring its children, so the failure text must be in its label.
    func testAFailedPhotoOrVideoAnnouncesCouldNotLoadInTheStageLabel() {
        let photo = item(pointer: #"{"contentType":"image/jpeg"}"#, caption: "Plot 14")
        let video = item(pointer: #"{"contentType":"video/mp4"}"#)
        XCTAssertEqual(
            StoryViewerPresenter.stageLabel(photo, kind: .photo, media: .failed(.decrypt)),
            "Photo, Couldn't load this story, Plot 14"
        )
        XCTAssertEqual(
            StoryViewerPresenter.stageLabel(video, kind: .video, media: .failed(.download)),
            "Video, Couldn't load this story"
        )
        XCTAssertEqual(StoryViewerPresenter.stageLabel(photo, kind: .photo, media: .loading), "Photo, Plot 14")
        XCTAssertEqual(
            StoryViewerPresenter.stageLabel(photo, kind: .photo, media: .ready(URL(fileURLWithPath: "/tmp/p.jpg"))),
            "Photo, Plot 14"
        )
    }

    func testOnlyAnHttpsLinkBecomesAChipAndItsPromptNamesTheHost() throws {
        let url = try XCTUnwrap(StoryViewerPresenter.link(item(body: "x", link: "https://garden.example/map?a=1")))
        XCTAssertEqual(url.absoluteString, "https://garden.example/map?a=1", "the URL is handed over unchanged")
        XCTAssertEqual(StoryViewerPresenter.openPrompt(for: url), "Open garden.example?")
        XCTAssertNil(StoryViewerPresenter.link(item(body: "x", link: "http://garden.example")))
        XCTAssertNil(StoryViewerPresenter.link(item(body: "x", link: "javascript:alert(1)")))
        XCTAssertNil(StoryViewerPresenter.link(item(body: "x")))
    }

    func testStaticCopy() {
        XCTAssertEqual(StoryViewerPresenter.loadFailed, "Couldn't load this story")
        XCTAssertEqual(StoryViewerPresenter.pauseLabel(isPaused: false), "Pause")
        XCTAssertEqual(StoryViewerPresenter.pauseLabel(isPaused: true), "Play")
        XCTAssertEqual(StoryViewerPresenter.goToChat, "Go to chat")
        XCTAssertEqual(StoryViewerPresenter.moreOptions, "More options")
        XCTAssertEqual(StoryViewerPresenter.close, "Close")
    }
}
