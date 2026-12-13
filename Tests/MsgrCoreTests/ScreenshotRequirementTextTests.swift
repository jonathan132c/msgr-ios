import MsgrCore
import XCTest

/// MSGR-33.17-IOS: the six system-row strings of a screenshot-requirement change, verbatim.
final class ScreenshotRequirementTextTests: XCTestCase {
    func testTheLocalFormReadsYou() {
        XCTAssertEqual(ScreenshotRequirementText.localChange(required: true), "You required screenshot blocking")
        XCTAssertEqual(
            ScreenshotRequirementText.localChange(required: false),
            "You stopped requiring screenshot blocking"
        )
    }

    func testTheRemoteFormNamesThePeer() {
        XCTAssertEqual(
            ScreenshotRequirementText.remoteChange(name: "Mara", required: true),
            "Mara requires screenshot blocking"
        )
        XCTAssertEqual(
            ScreenshotRequirementText.remoteChange(name: "Mara", required: false),
            "Mara stopped requiring screenshot blocking"
        )
    }

    func testTheGroupFormNamesNoOne() {
        XCTAssertEqual(
            ScreenshotRequirementText.groupChange(required: true),
            "Screenshot blocking is now required in this group"
        )
        XCTAssertEqual(
            ScreenshotRequirementText.groupChange(required: false),
            "Screenshot blocking is no longer required in this group"
        )
    }
}
