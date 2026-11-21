import MsgrCore
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.14-IOS: the composer's copy, exactly as the ticket and StoryCompose.dc.html state it.
final class StoryComposerPresenterTests: XCTestCase {
    func testTheCopyIsTheTicketsWording() {
        XCTAssertEqual(StoryComposerPresenter.textTab, "Text")
        XCTAssertEqual(StoryComposerPresenter.placeholder, "Type something")
        XCTAssertEqual(StoryComposerPresenter.fontStyle, "Font style")
        XCTAssertEqual(StoryComposerPresenter.addLink, "Add link")
        XCTAssertEqual(StoryComposerPresenter.linkInsecure, "Use an https link")
        XCTAssertEqual(StoryComposerPresenter.backgrounds, "Background colour")
        XCTAssertEqual(StoryComposerPresenter.sendTo, "Send to")
        XCTAssertEqual(StoryComposerPresenter.myStory, "My story")
        XCTAssertEqual(StoryComposerPresenter.myStorySubtitle, "Everyone you have a chat with")
        XCTAssertEqual(StoryComposerPresenter.footer, "Visible for 24 hours. Viewers can reply privately.")
        XCTAssertEqual(StoryComposerPresenter.post, "Post")
        XCTAssertEqual(StoryComposerPresenter.postFailed, "Couldn't post. Check your connection.")
        XCTAssertEqual(StoryComposerPresenter.discardTitle, "Discard this story?")
        XCTAssertEqual(StoryComposerPresenter.discard, "Discard")
        XCTAssertEqual(StoryComposerPresenter.keepEditing, "Keep editing")
        XCTAssertEqual(StoryComposerPresenter.cancel, "Cancel")
    }

    func testTheSixBackgroundsAreTheArtboardsInOrderAndTheSharedVocabulary() {
        XCTAssertEqual(StoryComposerPresenter.swatches.map(\.name), ["Moss", "Ocean", "Plum", "Clay", "Ink", "Rose"])
        XCTAssertEqual(
            StoryComposerPresenter.swatches.map(\.id),
            ["#3E6B14", "#1F5F8B", "#6B3FA0", "#B4532A", "#1C2226", "#A8325E"]
        )
        XCTAssertEqual(Set(StoryComposerPresenter.swatches.map(\.id)), StoryRules.backgrounds)
        XCTAssertEqual(StoryComposerPresenter.swatches.first?.id, StoryComposerModel.defaultBackground)
    }
}
