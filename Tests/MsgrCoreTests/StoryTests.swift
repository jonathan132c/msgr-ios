import MsgrCore
import XCTest

final class StoryTests: XCTestCase {
    func testExpiryUsesEarlierTimestampAndRejectsOverflow() {
        XCTAssertEqual(StoryRules.expiry(timestamp: 200, receivedAt: 100), 86_400_100)
        XCTAssertEqual(StoryRules.expiry(timestamp: 100, receivedAt: 200), 86_400_100)
        XCTAssertNil(StoryRules.expiry(timestamp: .max, receivedAt: .max))
        XCTAssertNil(StoryRules.expiry(timestamp: -1, receivedAt: 0))
    }

    func testATextStoryBodyIsCappedAtSevenHundredCharacters() {
        XCTAssertEqual(StoryRules.maxBodyLength, 700)
    }

    /// MSGR-23.9-IOS: a caption holds 200 characters; a video up to exactly 30 s is accepted.
    func testACaptionIsTwoHundredCharactersAndAVideoAtMostThirtySeconds() {
        XCTAssertEqual(StoryRules.maxCaptionLength, 200)
        XCTAssertEqual(StoryRules.maxVideoMilliseconds, 30000)
        XCTAssertTrue(StoryRules.isAcceptedVideo(milliseconds: 0))
        XCTAssertTrue(StoryRules.isAcceptedVideo(milliseconds: 30000))
        XCTAssertFalse(StoryRules.isAcceptedVideo(milliseconds: 30001))
        XCTAssertFalse(StoryRules.isAcceptedVideo(milliseconds: 31000))
        XCTAssertFalse(StoryRules.isAcceptedVideo(milliseconds: -1))
    }

    func testLinksRequireHTTPSAndAHost() {
        XCTAssertTrue(StoryRules.isSecureLink("https://example.org/rally"))
        for raw in ["http://example.org", "https:", "file:///tmp/x", "https://user:pw@example.org"] {
            XCTAssertFalse(StoryRules.isSecureLink(raw))
        }
    }
}
