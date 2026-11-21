import Foundation
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.6-IOS: the reply bar's model over the seeded fixture and the ONE manual story clock. A focused field stops
/// the story's time (measured on the bar's fill and the 5 s advance, not on any element), Send sends the trimmed reply
/// once to the current story's author and clears the field, React sends one reaction — and viewing alone sends nothing.
@MainActor
final class StoryViewerReplyModelTests: XCTestCase {
    private var rig: StoryViewerRig?

    override func setUp() async throws {
        rig = try StoryViewerRig()
    }

    override func tearDown() async throws {
        rig?.close()
    }

    private func mara() async throws -> (StoryViewerRig, StoryViewerModel) {
        let rig = try XCTUnwrap(rig)
        let viewer = try await rig.viewer(at: "Mara Okafor")
        XCTAssertEqual(viewer.current?.body, StoriesFixture.tomatoes)
        return (rig, viewer)
    }

    func testThePlaceholderNamesTheAuthorsFirstName() async throws {
        let (_, viewer) = try await mara()
        XCTAssertEqual(viewer.replyPlaceholder, "Reply to Mara…")
        XCTAssertEqual(StoryViewerPresenter.replyPlaceholder(name: nil), "Reply…")
        XCTAssertEqual(StoryViewerPresenter.reactLabel("🔥"), "React 🔥")
    }

    /// Red while focus does not fold into `isRunning`: the bar would keep filling and the 5 s advance would fire.
    func testFocusingTheFieldStopsProgressUntilFocusEnds() async throws {
        let (rig, viewer) = try await mara()
        await rig.advance(2000, viewer)
        XCTAssertEqual(viewer.progress, 0.4, accuracy: 0.0001)

        viewer.setReplyFocused(true)
        XCTAssertFalse(viewer.isRunning)
        await rig.advance(5000, viewer)
        XCTAssertEqual(viewer.progress, 0.4, accuracy: 0.0001, "the bar held while the field had focus")
        XCTAssertEqual(viewer.index, 1, "no advance while focused")

        viewer.setReplyFocused(false)
        await rig.advance(1000, viewer)
        XCTAssertEqual(viewer.progress, 0.6, accuracy: 0.0001, "the time resumes where it stopped")
        await rig.advance(2000, viewer)
        XCTAssertEqual(viewer.index, 2, "and the 5 s advance fires once the full time ran")
    }

    func testSendSendsTheTrimmedReplyOnceToTheAuthorAndClearsTheField() async throws {
        let (rig, viewer) = try await mara()
        let story = try XCTUnwrap(viewer.current)
        viewer.replyText = "  Count me in \n"

        await viewer.sendReply()

        XCTAssertEqual(rig.seams.sends, ["reply:\(StoriesFixture.mara):\(story.timestamp):Count me in"])
        XCTAssertEqual(viewer.replyText, "")
        XCTAssertFalse(viewer.isSendingReply)
    }

    func testABlankReplySendsNothingAndAFailedOneKeepsTheText() async throws {
        let (rig, viewer) = try await mara()
        viewer.replyText = "   "
        await viewer.sendReply()
        XCTAssertEqual(rig.seams.sends, [])

        rig.seams.sendsFail = true
        viewer.replyText = "Count me in"
        await viewer.sendReply()
        XCTAssertEqual(viewer.replyText, "Count me in", "a refused reply stays for another try")
    }

    func testEachReactSendsExactlyOneReactionAndNothingElseDoes() async throws {
        let (rig, viewer) = try await mara()
        let story = try XCTUnwrap(viewer.current)
        for emoji in StoryViewerModel.reactions {
            await viewer.react(emoji)
        }
        await viewer.react("👍")
        XCTAssertEqual(StoryViewerModel.reactions, ["❤️", "😂", "🔥"])
        XCTAssertEqual(rig.seams.sends, StoryViewerModel.reactions.map {
            "react:\(StoriesFixture.mara):\(story.timestamp):\($0)"
        })
    }

    /// The privacy pin at the model: opening, viewing, holding, paging and closing call no send seam.
    func testViewingWithoutSendOrReactSendsNothing() async throws {
        let (rig, viewer) = try await mara()
        viewer.setReplyFocused(true)
        viewer.setReplyFocused(false)
        viewer.setHeld(true)
        viewer.setHeld(false)
        viewer.next()
        await rig.settle(viewer)
        viewer.previous()
        await rig.settle(viewer)
        viewer.dismiss()
        XCTAssertEqual(rig.seams.sends, [])
    }
}
