@testable import MsgrAppShell
import XCTest

/// MSGR-4.19-IOS: the onboarding gate — onboarding or the tabs from the stored decision, and the launch memo that
/// lets a settled install show the tabs without waiting for the database open.
@MainActor
final class OnboardingGateTests: XCTestCase {
    private typealias CompletionLog = OnboardingModelTests.CompletionLog

    func testTheGateOpensOnboardingThenTheTabsWhenItFinishes() async throws {
        let log = CompletionLog()
        let gate = OnboardingGate(readStatus: { .needed }, makeModel: { onFinished in
            log.finish = onFinished
            return OnboardingModelTests.model().model
        })
        XCTAssertTrue(gate.blocksTabs, "the tabs showed before the stored row was read")

        await gate.resolve()
        guard case .onboarding = gate.phase else { return XCTFail("onboarding did not open") }
        XCTAssertTrue(gate.blocksTabs)

        try XCTUnwrap(log.finish)()
        XCTAssertFalse(gate.blocksTabs, "finishing did not hand back to the tabs")
    }

    func testTheGateGoesStraightToTheTabsWhenNotNeededOrUnreadable() async {
        for status in [OnboardingStatus.notNeeded, .unreadable] {
            let gate = OnboardingGate(readStatus: { status }, makeModel: { _ in
                XCTFail("built onboarding for \(status)")
                return OnboardingModelTests.model().model
            })
            await gate.resolve()
            XCTAssertFalse(gate.blocksTabs, "\(status)")
        }
    }

    func testASettledMemoOpensTheTabsWithoutReadingTheRow() async {
        let memo = InMemoryOnboardingMemo(settled: true)
        let gate = OnboardingGate(memo: memo, readStatus: {
            XCTFail("a settled launch still waited for the database")
            return .needed
        }, makeModel: { _ in
            XCTFail("a settled launch built onboarding")
            return OnboardingModelTests.model().model
        })
        XCTAssertFalse(gate.blocksTabs, "a settled launch blocked the tabs")
        await gate.resolve()
        XCTAssertFalse(gate.blocksTabs)
    }

    func testOnlyANotNeededRowOrAFinishedOnboardingSettlesTheMemo() async throws {
        let unreadable = InMemoryOnboardingMemo()
        let unread = OnboardingGate(memo: unreadable, readStatus: { .unreadable }, makeModel: { _ in
            OnboardingModelTests.model().model
        })
        await unread.resolve()
        XCTAssertFalse(unreadable.isSettled, "an unreadable row settled the memo")

        let notNeeded = InMemoryOnboardingMemo()
        let skipped = OnboardingGate(memo: notNeeded, readStatus: { .notNeeded }, makeModel: { _ in
            OnboardingModelTests.model().model
        })
        await skipped.resolve()
        XCTAssertTrue(notNeeded.isSettled, "a not-needed row did not settle the memo")

        let needed = InMemoryOnboardingMemo()
        let log = CompletionLog()
        let onboarded = OnboardingGate(memo: needed, readStatus: { .needed }, makeModel: { onFinished in
            log.finish = onFinished
            return OnboardingModelTests.model().model
        })
        await onboarded.resolve()
        XCTAssertFalse(needed.isSettled, "the memo settled before onboarding finished")
        try XCTUnwrap(log.finish)()
        XCTAssertEqual(needed.markCount, 1, "finishing did not settle the memo exactly once")
    }
}
