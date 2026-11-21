import MsgrCore
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.14-IOS: the composer's rules off the simulator — font cycle, default Moss, Ocean, the 700-character cap,
/// the https link rule, Post's blank gate, failure keeping the content and the two Cancel outcomes.
@MainActor
final class StoryComposerModelTests: XCTestCase {
    /// Records every post; fails while `failing` is set.
    private final class Relay: @unchecked Sendable {
        private let lock = NSLock()
        private var posts: [StoryComposePayload] = []
        var failing = false

        var recorded: [StoryComposePayload] {
            lock.withLock { posts }
        }

        var seams: StoryComposeSeams {
            StoryComposeSeams { [self] payload in
                let fail = lock.withLock { () -> Bool in
                    posts.append(payload)
                    return failing
                }
                if fail {
                    throw StoryPostFailure.unavailable
                }
            }
        }
    }

    private var closes = 0

    private func model(_ relay: Relay = Relay()) -> StoryComposerModel {
        StoryComposerModel(seams: relay.seams) { [weak self] in self?.closes += 1 }
    }

    func testItOpensBlankOnDisplayAndMossWithPostDisabled() {
        let model = model()
        XCTAssertEqual(model.text, "")
        XCTAssertEqual(model.font, "display")
        XCTAssertEqual(model.background, "#3E6B14")
        XCTAssertNil(model.link)
        XCTAssertFalse(model.canPost)
    }

    func testFontStyleCyclesBodyMonoDisplay() {
        let model = model()
        var seen: [String] = []
        for _ in 0 ..< 3 {
            model.cycleFont()
            seen.append(model.font)
        }
        XCTAssertEqual(seen, ["body", "mono", "display"])
        XCTAssertEqual(Set(StoryComposerModel.fontCycle), StoryRules.fonts)
    }

    func testOceanSelectsItsWireIdAndAnUnknownColourIsIgnored() {
        let model = model()
        model.selectBackground("#1F5F8B")
        XCTAssertEqual(model.background, "#1F5F8B")
        model.selectBackground("#FFFFFF")
        XCTAssertEqual(model.background, "#1F5F8B")
    }

    func testTheTextIsCappedAtSevenHundredCharacters() {
        let model = model()
        let kept = model.updateText(String(repeating: "a", count: 701))
        XCTAssertEqual(kept.count, 700)
        XCTAssertEqual(model.text.count, StoryRules.maxBodyLength)
    }

    func testBlankTextCannotBePosted() {
        let model = model()
        model.updateText("   \n ")
        XCTAssertFalse(model.canPost)
        model.updateText("Hi")
        XCTAssertTrue(model.canPost)
    }

    func testAnHTTPLinkIsRefusedAndAnHTTPSLinkBecomesTheChip() {
        let model = model()
        XCTAssertFalse(model.submitLink("http://example.com"))
        XCTAssertNil(model.link)
        XCTAssertEqual(model.linkError, "Use an https link")
        XCTAssertTrue(model.submitLink(" https://example.com "))
        XCTAssertEqual(model.link, "https://example.com")
        XCTAssertNil(model.linkError)
        XCTAssertEqual(StoryComposerPresenter.linkChip("https://example.com"), "example.com")
    }

    func testAPostSendsThePayloadAndCloses() async {
        let relay = Relay()
        let model = model(relay)
        model.updateText("Moving day is Sunday. Pizza for anyone with a dolly.")
        model.selectBackground("#1F5F8B")
        model.submitLink("https://example.com")

        await model.post()

        XCTAssertEqual(relay.recorded, [StoryComposePayload(
            body: "Moving day is Sunday. Pizza for anyone with a dolly.", background: "#1F5F8B", font: "display",
            link: "https://example.com"
        )])
        XCTAssertEqual(closes, 1)
        XCTAssertFalse(model.postFailed)
    }

    func testAFailedPostKeepsTextFontAndBackgroundAndStaysOpen() async {
        let relay = Relay()
        relay.failing = true
        let model = model(relay)
        model.updateText("Moving day")
        model.cycleFont()
        model.selectBackground("#1F5F8B")

        await model.post()

        XCTAssertTrue(model.postFailed)
        XCTAssertEqual(closes, 0)
        XCTAssertEqual(model.text, "Moving day")
        XCTAssertEqual(model.font, "body")
        XCTAssertEqual(model.background, "#1F5F8B")
        XCTAssertFalse(model.isPosting)
        XCTAssertTrue(model.canPost, "it can be posted again")
    }

    func testABlankPostIsNeverSent() async {
        let relay = Relay()
        let model = model(relay)
        await model.post()
        XCTAssertEqual(relay.recorded, [])
    }

    func testCancelWithNothingTypedClosesAtOnce() {
        let model = model()
        model.requestCancel()
        XCTAssertEqual(closes, 1)
        XCTAssertFalse(model.isConfirmingDiscard)
    }

    func testCancelWithTextAsksAndKeepEditingKeepsTheText() {
        let model = model()
        model.updateText("Moving day")
        model.requestCancel()
        XCTAssertTrue(model.isConfirmingDiscard)
        XCTAssertEqual(closes, 0)

        model.keepEditing()
        XCTAssertFalse(model.isConfirmingDiscard)
        XCTAssertEqual(model.text, "Moving day")
        XCTAssertEqual(closes, 0)
    }

    /// Both entry points call `openComposer`: one composer at a time, cleared when a post succeeds or Discard closes
    /// it.
    func testTheStoriesTabOpensOneComposerAndClosingClearsIt() async throws {
        let relay = Relay()
        let stories = StoriesModel(makeStore: { throw StoryPostFailure.unavailable }, composerSeams: relay.seams)

        stories.openComposer()
        let first = try XCTUnwrap(stories.composer)
        stories.openComposer()
        XCTAssertTrue(stories.composer === first, "a second tap opens no second composer")
        first.updateText("Hi")
        await first.post()
        XCTAssertNil(stories.composer, "success dismisses to the Stories tab")

        stories.openComposer()
        let second = try XCTUnwrap(stories.composer)
        XCTAssertFalse(second === first)
        second.updateText("Draft")
        second.requestCancel()
        second.discard()
        XCTAssertNil(stories.composer)
        XCTAssertEqual(relay.recorded.map(\.body), ["Hi"])
    }

    func testDiscardClosesWithoutPosting() {
        let relay = Relay()
        let model = model(relay)
        model.updateText("Moving day")
        model.requestCancel()

        model.discard()

        XCTAssertEqual(closes, 1)
        XCTAssertEqual(relay.recorded, [])
    }
}
