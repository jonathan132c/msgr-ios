@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.4-IOS: the shutter's press — a hold cancelled by the system (the first clip's microphone prompt taking the
/// touch) ends the hold exactly like a release, and the next press arms again.
final class ShutterPressTests: XCTestCase {
    func testATapArmsOnceAndItsReleaseIsATap() {
        var press = ShutterPress()
        XCTAssertTrue(press.changed(), "the first change did not arm the hold")
        XCTAssertFalse(press.changed(), "a later change re-armed the hold")
        XCTAssertFalse(press.ended(), "a tap's release ended a hold")
        XCTAssertTrue(press.releaseIsTap)
    }

    func testAHoldsReleaseEndsTheHoldAndIsNotATap() {
        var press = ShutterPress()
        _ = press.changed()
        XCTAssertTrue(press.holdFired())
        XCTAssertTrue(press.ended(), "the release did not end the hold")
        XCTAssertFalse(press.pressed)
        XCTAssertFalse(press.releaseIsTap, "the hold's release also took a photo")
    }

    /// The press is cancelled (no release): ending it ends the hold and clears the press, a second end does nothing,
    /// and the next press arms the hold again — its release is a tap once more.
    func testACancelledHoldEndsTheHoldAndTheNextPressArmsAgain() {
        var press = ShutterPress()
        _ = press.changed()
        _ = press.holdFired()

        XCTAssertTrue(press.ended(), "the cancelled hold was not ended")
        XCTAssertFalse(press.pressed, "the cancelled press stayed down")
        XCTAssertFalse(press.ended(), "the press ended twice")

        XCTAssertTrue(press.changed(), "the next press did not arm the hold")
        XCTAssertTrue(press.releaseIsTap, "the next press still read as the old hold")
        XCTAssertFalse(press.ended())
        XCTAssertTrue(press.releaseIsTap, "the next press's release was not a tap")
    }

    /// The hold delay passing after the press already ended records nothing.
    func testTheHoldNeverFiresAfterThePressEnded() {
        var press = ShutterPress()
        _ = press.changed()
        _ = press.ended()
        XCTAssertFalse(press.holdFired())
        XCTAssertTrue(press.releaseIsTap)
    }
}
