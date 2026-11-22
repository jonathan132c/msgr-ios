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

    /// MSGR-4.27-IOS: a post the notification center refused announced nothing, so its conversation's slot is freed
    /// for a later message of the same wake.
    func testACancelledAdmissionFreesTheConversationsSlotInTheSameWake() {
        var coalescer = NewMessageCoalescer()
        coalescer.beginWake()
        XCTAssertTrue(coalescer.admits("Alice"))

        coalescer.cancelAdmission("Alice")

        XCTAssertTrue(coalescer.admits("Alice"), "a refused post must not consume the wake's banner")
        XCTAssertFalse(coalescer.admits("Alice"), "the accepted banner still covers the rest of the wake")
        coalescer.endWake()
    }

    func testAnUnmatchedEndDoesNotUnderflow() {
        var coalescer = NewMessageCoalescer()
        coalescer.endWake()
        coalescer.beginWake()

        XCTAssertTrue(coalescer.admits("Alice"))
        XCTAssertFalse(coalescer.admits("Alice"), "the extra end did not leave the wake count negative")
    }

    func testPreflightDoesNotReserveATitleOrConsumeSound() {
        var coalescer = NewMessageCoalescer()
        coalescer.beginWake()

        XCTAssertTrue(coalescer.wouldAdmit("Alice"))
        XCTAssertTrue(coalescer.wouldAdmit("Alice"), "a second lookup can prepare the same title")
        XCTAssertFalse(coalescer.hasNotifiedInWake, "preparing a preview never consumes the first sound")
        XCTAssertTrue(coalescer.admits("Alice"), "only final admission reserves the title")
        XCTAssertFalse(coalescer.wouldAdmit("Alice"))
        XCTAssertFalse(coalescer.admits("Alice"), "final admission rejects a concurrent preview's duplicate")
        XCTAssertTrue(coalescer.wouldAdmit("Bob"))
        XCTAssertTrue(coalescer.hasNotifiedInWake, "preflight preserves the earlier admission")
        coalescer.endWake()
    }

    func testPreflightRespectsNestedWakesAndReset() {
        var coalescer = NewMessageCoalescer()
        XCTAssertTrue(coalescer.wouldAdmit("Alice"))
        XCTAssertTrue(coalescer.admits("Alice"))
        XCTAssertTrue(coalescer.wouldAdmit("Alice"), "outside a wake every text notifies")
        coalescer.beginWake()
        coalescer.beginWake()
        XCTAssertTrue(coalescer.wouldAdmit("Alice"))
        XCTAssertTrue(coalescer.admits("Alice"))

        coalescer.endWake()
        XCTAssertFalse(coalescer.wouldAdmit("Alice"), "the outer wake retains admission")
        coalescer.endWake()
        XCTAssertTrue(coalescer.wouldAdmit("Alice"))
        XCTAssertFalse(coalescer.hasNotifiedInWake)

        coalescer.beginWake()
        XCTAssertTrue(coalescer.wouldAdmit("Alice"), "a new wake starts fresh")
        XCTAssertFalse(coalescer.hasNotifiedInWake)
        coalescer.endWake()
    }
}
