@testable import MsgrConversationFeature
import XCTest

/// MSGR-5.5-IOS: a voice message plays through the earpiece at the ear and the loudspeaker away from it.
final class VoicePlaybackRouteTests: XCTestCase {
    func testThePlaybackSessionDoesNotDefaultToTheSpeaker() {
        XCTAssertFalse(
            VoicePlaybackRoute.categoryDefaultsToSpeaker,
            "with .defaultToSpeaker the earpiece override (.none) falls back to the loudspeaker"
        )
    }

    func testTheProximitySensorPicksTheEarpieceAtTheEarAndTheSpeakerAway() {
        XCTAssertEqual(VoicePlaybackRoute.forProximity(nearEar: true), .earpiece)
        XCTAssertEqual(VoicePlaybackRoute.forProximity(nearEar: false), .speaker)
    }
}
