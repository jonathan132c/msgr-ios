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

    /// MSGR-11.175-IOS: the Send to card's failed group read line and its Retry.
    func testTheGroupsUnavailableCopy() {
        XCTAssertEqual(StoryComposerPresenter.groupsUnavailable, "Couldn't load your groups.")
        XCTAssertEqual(StoryComposerPresenter.groupsRetry, "Retry")
    }

    /// MSGR-23.15-IOS: a group row's subtitle and identifier.
    func testAGroupRowReadsGroupStoryAndItsMemberCount() {
        XCTAssertEqual(StoryComposerPresenter.groupSubtitle(memberCount: 5), "Group story · 5 members")
        XCTAssertEqual(StoryComposerPresenter.groupSubtitle(memberCount: 23), "Group story · 23 members")
        XCTAssertEqual(StoryComposerPresenter.groupSubtitle(memberCount: 1), "Group story · 1 member")
        XCTAssertEqual(
            StoryComposerPresenter.groupIdentifier("5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"),
            "story-composer-audience-group-5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"
        )
    }

    /// MSGR-23.16-IOS: a custom list row's subtitle (the artboard's "Custom list · 8 people") and identifier, and the
    /// New custom list row's copy.
    func testACustomListRowReadsCustomListAndItsPeopleCount() {
        XCTAssertEqual(StoryComposerPresenter.listSubtitle(memberCount: 8), "Custom list · 8 people")
        XCTAssertEqual(StoryComposerPresenter.listSubtitle(memberCount: 2), "Custom list · 2 people")
        XCTAssertEqual(StoryComposerPresenter.listSubtitle(memberCount: 1), "Custom list · 1 person")
        XCTAssertEqual(StoryComposerPresenter.listIdentifier("l1"), "story-composer-audience-list-l1")
        XCTAssertEqual(StoryComposerPresenter.newList, "New custom list")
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

    /// MSGR-11.174-IOS: Post's title and accessibility label are one value, "Posting…" while a post is in flight.
    func testPostReadsPostingWhileAPostIsInFlight() {
        XCTAssertEqual(StoryComposerPresenter.postButtonLabel(isPosting: false), "Post")
        XCTAssertEqual(StoryComposerPresenter.postButtonLabel(isPosting: true), "Posting…")
    }

    /// MSGR-11.174-IOS: VoiceOver hears each background's swatch name and each font's name, never a wire id.
    func testTheCanvasBackgroundAndFontReadTheirNamesNotWireIds() {
        XCTAssertEqual(StoryComposerPresenter.backgroundName("#3E6B14"), "Moss")
        for swatch in StoryComposerPresenter.swatches {
            XCTAssertEqual(StoryComposerPresenter.backgroundName(swatch.id), swatch.name)
        }
        XCTAssertEqual(StoryComposerPresenter.backgroundName("#FFFFFF"), "#FFFFFF", "an unknown id is read as it is")
        XCTAssertEqual(StoryComposerModel.fontCycle.map(StoryComposerPresenter.fontName), ["Display", "Body", "Mono"])
        XCTAssertEqual(StoryComposerPresenter.fontName("serif"), "serif", "an unknown id is read as it is")
    }

    /// MSGR-23.9-IOS: the three segments in the artboard's order and the photo / video copy.
    func testThePhotoAndVideoCopy() {
        XCTAssertEqual(StoryComposerTab.allCases.map(StoryComposerPresenter.tabTitle), ["Text", "Photo", "Video"])
        XCTAssertEqual(
            StoryComposerTab.allCases.map(StoryComposerPresenter.tabIdentifier),
            ["story-composer-tab-text", "story-composer-tab-photo", "story-composer-tab-video"]
        )
        XCTAssertEqual(StoryComposerPresenter.videoTooLong, "Videos can be up to 30 seconds")
        XCTAssertEqual(StoryComposerPresenter.mediaUnavailable, "Couldn't load that item. Try another.")
        XCTAssertEqual(StoryComposerPresenter.photoUndecodable, "Couldn't show that photo. Try another.")
        XCTAssertEqual(StoryComposerPresenter.mediaLoading, "Loading")
        XCTAssertEqual(StoryComposerPresenter.choosePhoto, "Choose a photo")
        XCTAssertEqual(StoryComposerPresenter.chooseVideo, "Choose a video")
        XCTAssertEqual(StoryComposerPresenter.captionPlaceholder, "Add a caption")
        XCTAssertEqual(StoryComposerPresenter.videoMuted, "muted")
    }
}
