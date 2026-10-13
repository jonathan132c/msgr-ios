import Foundation
@testable import MsgrAppShell
import MsgrRegistration
import XCTest

/// MSGR-11.8-IOS: a rejected code or PIN is announced to VoiceOver (once per appearance, never when cleared), and
/// the number and code screens show progress exactly while their request is in flight.
final class RegistrationAccessibilityTests: XCTestCase {
    func testNewFailureIsAnnounced() {
        XCTAssertEqual(
            RegistrationAnnouncement.failure(previous: nil, current: "That PIN is not right."),
            "That PIN is not right."
        )
    }

    func testChangedFailureIsAnnounced() {
        XCTAssertEqual(
            RegistrationAnnouncement.failure(previous: "That PIN is not right.", current: "Too many attempts."),
            "Too many attempts."
        )
    }

    func testClearedOrUnchangedFailureIsNotAnnounced() {
        XCTAssertNil(RegistrationAnnouncement.failure(previous: "That PIN is not right.", current: nil))
        XCTAssertNil(RegistrationAnnouncement.failure(previous: nil, current: nil))
        XCTAssertNil(RegistrationAnnouncement.failure(previous: "Same.", current: "Same."))
    }

    func testRepeatedRejectionIsAnnouncedAgainAfterTheMachineClearsIt() {
        let message = RegistrationFailure.incorrectCode.message
        XCTAssertNil(RegistrationAnnouncement.failure(previous: message, current: nil))
        XCTAssertEqual(RegistrationAnnouncement.failure(previous: nil, current: message), message)
    }

    func testFailureAScreenIsBuiltWithIsAnnouncedOnAppear() {
        // The wrong-PIN path: the PIN screen is torn down for `.registering` and rebuilt with the failure already set.
        let message = RegistrationFailure.incorrectPin.message
        XCTAssertEqual(RegistrationAnnouncement.onAppear(failure: message), message)
        XCTAssertNil(RegistrationAnnouncement.onAppear(failure: nil))
    }

    func testProgressShowsOnlyWhileACodeIsRequestedOrVerified() {
        XCTAssertTrue(RegistrationState.requestingCode.isAwaitingServer)
        XCTAssertTrue(RegistrationState.verifying.isAwaitingServer)
        XCTAssertFalse(RegistrationState.enteringNumber.isAwaitingServer)
        XCTAssertFalse(RegistrationState.awaitingCode(resendAvailableAt: nil).isAwaitingServer)
        XCTAssertFalse(RegistrationState.verified.isAwaitingServer)
        XCTAssertFalse(RegistrationState.registering.isAwaitingServer)
        XCTAssertFalse(RegistrationState.needsRegistrationLockPin(timeRemaining: 60000).isAwaitingServer)
    }
}
