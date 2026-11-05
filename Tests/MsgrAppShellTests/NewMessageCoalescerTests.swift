@testable import MsgrAppShell
import XCTest

/// MSGR-11.16-IOS: one banner per conversation per push wake; outside a wake every text notifies.
final class NewMessageCoalescerTests: XCTestCase {
    func testOutsideAWakeEveryTitleIsAdmitted() {
        var coalescer = NewMessageCoalescer()

        XCTAssertTrue(coalescer.admits("Alice"))
        XCTAssertTrue(coalescer.admits("Alice"), "the socket's background grace notifies per text, as before")
    }

    func testInsideAWakeARepeatedTitleIsRefusedAndANewOneAdmitted() {
        var coalescer = NewMessageCoalescer()
        coalescer.beginWake()

        XCTAssertTrue(coalescer.admits("Alice"))
        XCTAssertFalse(coalescer.admits("Alice"), "one banner per conversation per wake")
        XCTAssertTrue(coalescer.admits("Bob"))
        XCTAssertFalse(coalescer.admits("Bob"))
    }

    func testNestedWakesForgetOnlyWhenTheLastEnds() {
        var coalescer = NewMessageCoalescer()
        coalescer.beginWake()
        coalescer.beginWake()
        XCTAssertTrue(coalescer.admits("Alice"))

        coalescer.endWake()
        XCTAssertFalse(coalescer.admits("Alice"), "a wake is still running")

        coalescer.endWake()
        XCTAssertTrue(coalescer.admits("Alice"), "no wake is running")
    }

    func testANewWakeNotifiesTheSameConversationAgain() {
        var coalescer = NewMessageCoalescer()
        coalescer.beginWake()
        XCTAssertTrue(coalescer.admits("Alice"))
        coalescer.endWake()

        coalescer.beginWake()
        XCTAssertTrue(coalescer.admits("Alice"))
        coalescer.endWake()
    }

    /// MSGR-4.24-IOS: only a wake's first banner plays the alert push's sound; the next wake starts over.
    func testHasNotifiedInWakeIsTrueOnlyAfterAWakesFirstAdmittedBanner() {
        var coalescer = NewMessageCoalescer()
        XCTAssertTrue(coalescer.admits("Alice"))
        XCTAssertFalse(coalescer.hasNotifiedInWake, "outside a wake nothing is recorded")

        coalescer.beginWake()
        XCTAssertFalse(coalescer.hasNotifiedInWake, "the wake's first banner sounds")
        XCTAssertTrue(coalescer.admits("Alice"))
        XCTAssertTrue(coalescer.hasNotifiedInWake, "a later banner of the same wake is silent")
        coalescer.endWake()

        coalescer.beginWake()
        XCTAssertFalse(coalescer.hasNotifiedInWake, "a new wake's first banner sounds again")
        coalescer.endWake()
    }

    func testAnUnmatchedEndDoesNotUnderflow() {
        var coalescer = NewMessageCoalescer()
        coalescer.endWake()
        coalescer.beginWake()

        XCTAssertTrue(coalescer.admits("Alice"))
        XCTAssertFalse(coalescer.admits("Alice"), "the extra end did not leave the wake count negative")
    }
}
