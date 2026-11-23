import MsgrCore
import MsgrStorage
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
        /// What the groups seam answers; nil makes it throw.
        var groups: [StoryGroupAudience]? = []

        var recorded: [StoryComposePayload] {
            lock.withLock { posts }
        }

        var seams: StoryComposeSeams {
            StoryComposeSeams(
                post: { [self] payload in
                    let fail = lock.withLock { () -> Bool in
                        posts.append(payload)
                        return failing
                    }
                    if fail {
                        throw StoryPostFailure.unavailable
                    }
                },
                groups: { [self] in
                    guard let groups = lock.withLock({ groups }) else { throw StoryPostFailure.unavailable }
                    return groups
                }
            )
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

    // MARK: - MSGR-23.15-IOS: Send to › a group

    private static let tenants = StoryGroupAudience(
        id: "5E1B8A3C-0D2F-4B6A-9C7E-1F2A3B4C5D6E", name: "Tenants Union", memberCount: 5
    )

    func testMyStoryIsSelectedUntilAGroupRowIsChosen() async {
        let relay = Relay()
        relay.groups = [Self.tenants]
        let model = model(relay)
        XCTAssertEqual(model.audience, .myStory)
        XCTAssertEqual(model.groups, [])

        await model.loadGroups()
        XCTAssertEqual(model.groups.map(\.id), ["5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"], "ids are lowercased")
        XCTAssertEqual(model.audience, .myStory)

        model.selectAudience(.group(id: Self.tenants.id))
        XCTAssertEqual(model.audience, .group(id: "5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"))
        model.selectAudience(.myStory)
        XCTAssertEqual(model.audience, .myStory, "radio: choosing My story deselects the group")
    }

    func testAGroupThatIsNotListedCannotBeSelected() async {
        let model = model()
        await model.loadGroups()
        model.selectAudience(.group(id: Self.tenants.id))
        XCTAssertEqual(model.audience, .myStory)
    }

    func testAPostCarriesTheSelectedGroupAndAFailureKeepsIt() async {
        let relay = Relay()
        relay.groups = [Self.tenants]
        relay.failing = true
        let model = model(relay)
        await model.loadGroups()
        model.selectAudience(.group(id: Self.tenants.id))
        model.updateText("Moving day")

        await model.post()

        XCTAssertEqual(relay.recorded.map(\.audience), [.group(id: Self.tenants.id)])
        XCTAssertTrue(model.postFailed)
        XCTAssertEqual(model.audience, .group(id: Self.tenants.id), "a failed post keeps the selection")
        XCTAssertEqual(closes, 0)
    }

    func testAnUnreadableGroupListLeavesMyStory() async {
        let relay = Relay()
        relay.groups = nil
        let model = model(relay)
        await model.loadGroups()
        XCTAssertEqual(model.groups, [])
        XCTAssertEqual(model.audience, .myStory)
        XCTAssertTrue(model.groupsFailed, "a failed read is distinguishable from no groups")
    }

    /// MSGR-11.175-IOS: a failed group read is announced, never collapsed into "no groups".
    func testAFailedGroupsReadIsDistinguishableFromNoGroups() async {
        let empty = model()
        await empty.loadGroups()
        XCTAssertEqual(empty.groups, [])
        XCTAssertFalse(empty.groupsFailed, "a clean empty answer is no groups, not a failure")

        let relay = Relay()
        relay.groups = nil
        let failed = model(relay)
        await failed.loadGroups()
        XCTAssertEqual(failed.groups, [])
        XCTAssertTrue(failed.groupsFailed)
        XCTAssertEqual(failed.audience, .myStory, "My story stays selected")
        failed.updateText("Moving day")
        XCTAssertTrue(failed.canPost, "My story stays usable")
    }

    func testRetryAfterAFailedGroupsReadClearsTheErrorAndListsGroups() async {
        let relay = Relay()
        relay.groups = nil
        let model = model(relay)
        await model.loadGroups()
        XCTAssertTrue(model.groupsFailed)

        relay.groups = [Self.tenants]
        await model.loadGroups()

        XCTAssertFalse(model.groupsFailed)
        XCTAssertEqual(model.groups.map(\.id), [Self.tenants.id])
    }

    func testASelectedGroupThatDisappearsFallsBackToMyStory() async {
        let relay = Relay()
        relay.groups = [Self.tenants]
        let model = model(relay)
        await model.loadGroups()
        model.selectAudience(.group(id: Self.tenants.id))

        relay.groups = []
        await model.loadGroups()

        XCTAssertEqual(model.audience, .myStory)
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
