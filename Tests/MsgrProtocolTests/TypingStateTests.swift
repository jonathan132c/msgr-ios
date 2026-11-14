import Foundation
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-22.4-IOS: the one in-memory typing map — 15 s expiry on the injected clock (the timer) told apart from an
/// explicit stop, start order, per-conversation clears, every conversation kept (on screen or not), and one change
/// announcement per change.
final class TypingStateTests: XCTestCase {
    /// A settable clock.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = Date(timeIntervalSince1970: 1_700_000_000)

        var now: Date {
            lock.withLock { current }
        }

        func advance(_ seconds: TimeInterval) {
            lock.withLock { current += seconds }
        }
    }

    private let mara = "11111111-1111-4111-8111-111111111111"
    private let ines = "22222222-2222-4222-8222-222222222222"
    private let jonas = "33333333-3333-4333-8333-333333333333"

    private func state(_ clock: Clock) -> TypingState {
        // `sleep` does not return within a test, so the expiry is read only from the clock here.
        TypingState(now: { clock.now }, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
    }

    func testTheExpiryIsTheFifteenSecondsMSGR46AlreadyUses() {
        XCTAssertEqual(TypingState.expiry, TypingThrottle.incomingDisplay)
        XCTAssertEqual(TypingState.expiry, 15)
    }

    func testAnEntryClearsFifteenSecondsAfterItsLastStartedWithNoFurtherSignal() async {
        let clock = Clock()
        let typing = state(clock)
        await typing.started(conversationID: "mara", aci: mara)

        clock.advance(14.9)
        let before = await typing.snapshot()
        XCTAssertEqual(before, ["mara": [mara]], "the entry cleared before 15 s without a stop")

        clock.advance(0.1)
        let after = await typing.snapshot()
        XCTAssertEqual(after, [:], "the entry outlived 15 s without a refresh")
    }

    func testAStoppedClearsAtOnceWellInsideTheFifteenSeconds() async {
        let clock = Clock()
        let typing = state(clock)
        await typing.started(conversationID: "mara", aci: mara)
        clock.advance(1)

        await typing.stopped(conversationID: "mara", aci: mara)

        let snapshot = await typing.snapshot()
        XCTAssertEqual(snapshot, [:], "the clear came from the stop, not the timer: only 1 s passed")
    }

    func testARefreshedStartedRestartsTheFifteenSeconds() async {
        let clock = Clock()
        let typing = state(clock)
        await typing.started(conversationID: "mara", aci: mara)
        clock.advance(10)
        await typing.started(conversationID: "mara", aci: mara)
        clock.advance(10)

        let snapshot = await typing.snapshot()
        XCTAssertEqual(snapshot, ["mara": [mara]])
    }

    func testTypersKeepTheirStartOrderAndClearPerConversation() async {
        let clock = Clock()
        let typing = state(clock)
        await typing.started(conversationID: "group", aci: ines)
        await typing.started(conversationID: "group", aci: jonas)
        await typing.started(conversationID: "group", aci: ines)
        await typing.started(conversationID: "mara", aci: mara)

        let both = await typing.snapshot()
        XCTAssertEqual(both, ["group": [ines, jonas], "mara": [mara]])

        await typing.stopped(conversationID: "group", aci: mara)
        await typing.stopped(conversationID: "mara", aci: ines)
        let unchanged = await typing.snapshot()
        XCTAssertEqual(unchanged, both, "a stop for another conversation's typer changed an entry")

        await typing.stopped(conversationID: "group", aci: ines)
        let one = await typing.snapshot()
        XCTAssertEqual(one, ["group": [jonas], "mara": [mara]])
    }

    func testThreeConversationsAtOnceAreAllKept() async {
        let typing = state(Clock())
        for (conversation, aci) in [("a", mara), ("b", ines), ("c", jonas)] {
            await typing.started(conversationID: conversation, aci: aci)
        }

        let snapshot = await typing.snapshot()
        XCTAssertEqual(snapshot, ["a": [mara], "b": [ines], "c": [jonas]])
    }

    func testAcisAreKeptLowercased() async {
        let typing = state(Clock())
        await typing.started(conversationID: "mara", aci: mara.uppercased())
        await typing.stopped(conversationID: "mara", aci: mara)

        let snapshot = await typing.snapshot()
        XCTAssertEqual(snapshot, [:])
    }

    func testRefreshesKeepOneExpiryWaitPerEntryAndAStopCancelsIt() async {
        let typing = state(Clock())
        for _ in 0 ..< 20 {
            await typing.started(conversationID: "mara", aci: mara)
        }
        let afterRefreshes = await typing.pendingExpiryCount
        XCTAssertEqual(afterRefreshes, 1, "every refresh left its own sleeping expiry task behind")

        await typing.started(conversationID: "group", aci: ines)
        await typing.started(conversationID: "group", aci: jonas)
        let threeEntries = await typing.pendingExpiryCount
        XCTAssertEqual(threeEntries, 3)

        await typing.stopped(conversationID: "group", aci: ines)
        let afterStop = await typing.pendingExpiryCount
        XCTAssertEqual(afterStop, 2, "a stop left the cleared entry's expiry wait running")
    }

    func testChangesAreAnnouncedAndAnExpiryIsScheduledPerStart() async {
        let clock = Clock()
        let sleeps = AsyncStream<Void>.makeStream()
        // Each expiry wait returns at once, after recording that it was scheduled.
        let typing = TypingState(now: { clock.now }, sleep: { _ in sleeps.continuation.yield() })
        var changes = await typing.changes().makeAsyncIterator()
        var scheduled = sleeps.stream.makeAsyncIterator()

        let initial: Void? = await changes.next()
        XCTAssertNotNil(initial, "no initial announcement")

        clock.advance(20)
        await typing.started(conversationID: "mara", aci: mara)
        let started: Void? = await changes.next()
        XCTAssertNotNil(started, "a start was not announced")

        let expiryScheduled: Void? = await scheduled.next()
        XCTAssertNotNil(expiryScheduled)
        clock.advance(15)
        await typing.started(conversationID: "other", aci: ines)
        let next: Void? = await changes.next()
        XCTAssertNotNil(next)
        let snapshot = await typing.snapshot()
        XCTAssertEqual(snapshot, ["other": [ines]], "Mara's entry did not expire on the clock")
    }
}
