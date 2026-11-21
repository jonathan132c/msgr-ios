import Foundation
import MsgrCore
@testable import MsgrStorage
@testable import MsgrStoriesFeature
import XCTest

/// MSGR-23.12-IOS: the viewer over a real encrypted store, StoriesFixture and ONE manual clock. Timer expiry, an
/// explicit Pause, a held press and story expiry are each driven and asserted on their own.
@MainActor
final class StoryViewerModelTests: XCTestCase {
    private var rig: StoryViewerRig?

    override func setUp() async throws {
        rig = try StoryViewerRig()
    }

    override func tearDown() async throws {
        rig?.close()
        rig = nil
    }

    private func viewer(_ name: String = "Mara Okafor") async throws -> (StoryViewerRig, StoryViewerModel) {
        let rig = try XCTUnwrap(rig)
        return try await (rig, rig.viewer(at: name))
    }

    func testMaraOpensAtHerFirstUnviewedStoryWithThreeBarsAndTheArtboardSubtitle() async throws {
        let (_, model) = try await viewer()
        XCTAssertEqual(model.row?.name, "Mara Okafor")
        XCTAssertEqual(model.items.count, 3)
        XCTAssertEqual(model.index, 1)
        XCTAssertEqual(model.current?.body, StoriesFixture.tomatoes)
        XCTAssertEqual(model.subtitle, "2 h ago · 2 of 3")
        XCTAssertEqual(try StoryViewerPresenter.stageLabel(XCTUnwrap(model.current)), StoriesFixture.tomatoes)
    }

    func testAFullyViewedRowOpensAtItsFirstStory() async throws {
        let (_, model) = try await viewer("Priya Lal")
        XCTAssertEqual(model.index, 0)
        XCTAssertEqual(model.subtitle, "21 h ago · 1 of 2")
    }

    func testTheTimerAdvancesAtExactlyFiveSecondsAndFillsLinearly() async throws {
        let (rig, model) = try await viewer()
        await rig.advance(2500, model)
        XCTAssertEqual(model.progress, 0.5, accuracy: 0.0001)
        await rig.advance(2499, model)
        XCTAssertEqual(model.index, 1, "4.999 s is not yet the end of a 5 s story")
        await rig.advance(1, model)
        XCTAssertEqual(model.index, 2)
        XCTAssertEqual(model.subtitle, "2 h ago · 3 of 3")
        XCTAssertEqual(model.progress, 0)
    }

    func testPauseStopsProgressAndPlayResumesItWhereItStopped() async throws {
        let (rig, model) = try await viewer()
        await rig.advance(2000, model)
        model.togglePause()
        XCTAssertTrue(model.isPaused)
        XCTAssertEqual(StoryViewerPresenter.pauseLabel(isPaused: model.isPaused), "Play")
        await rig.advance(10000, model)
        XCTAssertEqual(model.index, 1, "an explicit stop never advances at the story's 5 s mark")
        XCTAssertEqual(model.progress, 0.4, accuracy: 0.0001)
        model.togglePause()
        XCTAssertEqual(StoryViewerPresenter.pauseLabel(isPaused: model.isPaused), "Pause")
        await rig.advance(1000, model)
        XCTAssertEqual(model.progress, 0.6, accuracy: 0.0001)
        await rig.advance(2000, model)
        XCTAssertEqual(model.index, 2)
    }

    func testAHeldPressFreezesProgressUntilReleased() async throws {
        let (rig, model) = try await viewer()
        model.setHeld(true)
        await rig.advance(3000, model)
        XCTAssertEqual(model.progress, 0)
        XCTAssertEqual(model.index, 1)
        model.setHeld(false)
        await rig.advance(1000, model)
        XCTAssertEqual(model.progress, 0.2, accuracy: 0.0001)
    }

    func testPreviousAndNextMoveWithinTheRow() async throws {
        let (rig, model) = try await viewer()
        model.previous()
        await rig.settle(model)
        XCTAssertEqual(model.subtitle, "23 h ago · 1 of 3")
        model.previous()
        await rig.settle(model)
        XCTAssertEqual(model.index, 0, "back from the first story of the first row restarts it")
        model.next()
        model.next()
        await rig.settle(model)
        XCTAssertEqual(model.index, 2)
    }

    func testTheTapZonesAreTheLeftThirdBackAndTheRightTwoThirdsForward() {
        let width: CGFloat = 390
        let still = CGSize.zero
        func action(_ x: CGFloat, held: TimeInterval = 0.05, moved: CGSize = still) -> StoryViewerGestures.Action {
            StoryViewerGestures.action(translation: moved, location: CGPoint(x: x, y: 400), width: width, held: held)
        }
        XCTAssertEqual(action(10), .previous)
        XCTAssertEqual(action(129), .previous)
        XCTAssertEqual(action(131), .next)
        XCTAssertEqual(action(380), .next)
        XCTAssertEqual(action(380, held: 3), StoryViewerGestures.Action.none, "a long press only held the story")
        XCTAssertEqual(action(200, moved: CGSize(width: 4, height: 200)), .dismiss)
        XCTAssertEqual(action(200, moved: CGSize(width: 200, height: 100)), StoryViewerGestures.Action.none)
    }

    func testAfterARowsLastStoryTheNextRowInTabOrderOpens() async throws {
        let (rig, model) = try await viewer()
        await rig.advance(5000, model)
        await rig.advance(5000, model)
        XCTAssertEqual(model.row?.name, "Tenants Union")
        XCTAssertEqual(model.subtitle, "4 h ago · 1 of 1")
        XCTAssertFalse(model.isDismissed)
    }

    func testWhileTheNextRowLoadsNoStoryOfThePreviousRowShowsUnderTheNewAuthor() async throws {
        let (rig, model) = try await viewer()
        model.next()
        await rig.settle(model)
        XCTAssertEqual(model.subtitle, "2 h ago · 3 of 3")
        model.next()
        XCTAssertTrue(model.isLoadingRow)
        XCTAssertEqual(model.row?.name, "Tenants Union")
        XCTAssertNil(model.current, "Mara's last story is still on the stage under Tenants Union's name")
        XCTAssertTrue(model.items.isEmpty, "Mara's bars are still drawn under Tenants Union's name")
        XCTAssertEqual(model.subtitle, "")
        await rig.settle(model)
        XCTAssertEqual(model.subtitle, "4 h ago · 1 of 1")
    }

    func testTheTickLoopSlowsDownWhileNothingAdvances() async throws {
        let (_, model) = try await viewer()
        XCTAssertEqual(model.tickInterval, StoryViewerModel.runningTickInterval)
        model.togglePause()
        XCTAssertEqual(model.tickInterval, StoryViewerModel.idleTickInterval)
        model.togglePause()
        model.reducesMotion = true
        XCTAssertEqual(model.tickInterval, StoryViewerModel.idleTickInterval)
    }

    func testTheViewerDismissesAfterTheLastRow() async throws {
        let rig = try XCTUnwrap(rig)
        let dismissed = expectation(description: "the viewer reported its dismissal")
        let model = try await rig.viewer(at: "Priya Lal") { dismissed.fulfill() }
        model.next()
        await rig.settle(model)
        XCTAssertEqual(model.index, 1)
        model.next()
        await rig.settle(model)
        XCTAssertTrue(model.isDismissed)
        await fulfillment(of: [dismissed], timeout: 1)
    }

    func testRowOrderIsSnapshottedSoViewingNeverReordersTheRowsStillToCome() async throws {
        let (rig, model) = try await viewer()
        let names = model.rows.map(\.name)
        XCTAssertEqual(names, ["Mara Okafor", "Tenants Union", "Jonas Reyes", "Dad", "Priya Lal"])
        model.next()
        await rig.settle(model)
        XCTAssertEqual(model.rows.map(\.name), names)
    }

    func testShowingAStoryMarksItViewedLocallyOnly() async throws {
        let (rig, model) = try await viewer()
        let tomatoes = try XCTUnwrap(model.current)
        let stored = try rig.store.records().first { $0.content.timestamp == tomatoes.timestamp }
        XCTAssertEqual(stored?.viewed, true)
        let third = try rig.store.records().first { $0.content.body == "Plot 14 is open all afternoon." }
        XCTAssertEqual(third?.viewed, false, "a story not yet shown stays unviewed")
        XCTAssertTrue(rig.seams.mediaRequests.isEmpty)
        XCTAssertTrue(rig.seams.openedChats.isEmpty)
        XCTAssertTrue(rig.seams.openedLinks.isEmpty)
    }

    func testAnExpiredShownStoryIsSkippedItsBarRemovedThenTheViewerDismissesWhenNoneRemain() async throws {
        let (rig, model) = try await viewer()
        model.previous()
        await rig.settle(model)
        model.togglePause()
        XCTAssertEqual(model.items.count, 3)
        await rig.advance(60001, model)
        XCTAssertEqual(model.items.count, 2, "the expired story's bar is removed")
        XCTAssertEqual(model.current?.body, StoriesFixture.tomatoes)
        XCTAssertEqual(model.subtitle, "2 h ago · 1 of 2")
        await rig.advance(StoryRules.lifetimeMilliseconds, model)
        XCTAssertTrue(model.isDismissed, "no unexpired story remains in any row")
    }

    func testAnExpiredStoryElsewhereInTheRowDropsOnlyItsBar() async throws {
        let (rig, model) = try await viewer()
        model.togglePause()
        await rig.advance(60001, model)
        XCTAssertEqual(model.items.count, 2)
        XCTAssertEqual(model.current?.body, StoriesFixture.tomatoes)
        XCTAssertEqual(model.index, 0)
    }

    func testReducedMotionDrawsHalfAFillAndNeverAdvances() async throws {
        let (rig, model) = try await viewer()
        model.reducesMotion = true
        await rig.advance(10000, model)
        XCTAssertEqual(model.index, 1)
        XCTAssertEqual(model.displayedProgress, 0.5)
        model.next()
        await rig.settle(model)
        XCTAssertEqual(model.index, 2, "taps still move")
    }

    func testAccessibilityActionsCallTheSameMovesAsTheTaps() async throws {
        let (rig, model) = try await viewer()
        XCTAssertEqual(StoryViewerPresenter.previousStory, "Previous story")
        XCTAssertEqual(StoryViewerPresenter.nextStory, "Next story")
        model.next()
        await rig.settle(model)
        XCTAssertEqual(model.index, 2)
        model.previous()
        await rig.settle(model)
        XCTAssertEqual(model.index, 1)
    }

    func testGoToChatClosesTheViewerAndHandsOverTheAuthor() async throws {
        let (rig, model) = try await viewer()
        model.goToChat()
        XCTAssertTrue(model.isDismissed)
        XCTAssertEqual(rig.seams.openedChats, [StoriesFixture.mara])
    }

    func testTheOneTimeInputDrivesTheSubtitleAgeAndTheExpiryTogether() async throws {
        let (rig, model) = try await viewer()
        model.togglePause()
        await rig.advance(1_800_000, model)
        XCTAssertEqual(model.subtitle, "3 h ago · 1 of 2", "the age moved and the oldest story expired on one clock")
        XCTAssertEqual(model.current?.body, StoriesFixture.tomatoes)
    }
}
