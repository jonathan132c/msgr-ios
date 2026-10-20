import MsgrCore
import XCTest

/// MSGR-8.3-IOS: the call value types the coordinator and the call screen share.
final class CallStateTests: XCTestCase {
    func testTheRelayLineComesFromTheSelectedPairsCandidateTypes() {
        XCTAssertEqual(CallTransportState(localCandidateType: "relay", remoteCandidateType: "host"), .relayed)
        XCTAssertEqual(CallTransportState(localCandidateType: "host", remoteCandidateType: "relay"), .relayed)
        XCTAssertEqual(CallTransportState(localCandidateType: "RELAY", remoteCandidateType: "srflx"), .relayed)
        XCTAssertEqual(CallTransportState(localCandidateType: "host", remoteCandidateType: "srflx"), .direct)
        XCTAssertEqual(CallTransportState(localCandidateType: "prflx", remoteCandidateType: "host"), .direct)
    }

    func testTheStatusLineNamesTheTransport() {
        XCTAssertEqual(CallTransportState.relayed.statusText, "Encrypted · relayed")
        XCTAssertEqual(CallTransportState.direct.statusText, "Encrypted · direct")
        XCTAssertEqual(CallTransportState.unknown.statusText, "Encrypted")
    }

    func testTheDurationIsMinutesAndSecondsThenHours() {
        XCTAssertEqual(CallDurationFormatter.string(seconds: 0), "0:00")
        XCTAssertEqual(CallDurationFormatter.string(seconds: 9), "0:09")
        XCTAssertEqual(CallDurationFormatter.string(seconds: 75), "1:15")
        XCTAssertEqual(CallDurationFormatter.string(seconds: 3599), "59:59")
        XCTAssertEqual(CallDurationFormatter.string(seconds: 3600), "1:00:00")
        XCTAssertEqual(CallDurationFormatter.string(seconds: 3725), "1:02:05")
        XCTAssertEqual(CallDurationFormatter.string(seconds: -5), "0:00")
    }

    /// MSGR-8.4-IOS: only `.on` is an active camera; a denied permission never reads as one.
    func testOnlyAnOnCameraIsActiveAndFlipAlternates() {
        XCTAssertTrue(CallCameraState.on.isActive)
        XCTAssertFalse(CallCameraState.off.isActive)
        XCTAssertFalse(CallCameraState.denied.isActive)
        XCTAssertEqual(CameraFacing.front.flipped, .back)
        XCTAssertEqual(CameraFacing.back.flipped, .front)
    }

    func testTheCallScreenIsSensitive() {
        XCTAssertTrue(SensitiveScreen.allCases.contains(.call))
        XCTAssertEqual(SensitiveScreen.call.rawValue, "call")
    }
}
