import Foundation
@testable import MsgrAppShell
@testable import MsgrStorage
import XCTest

/// MSGR-33.7-IOS: a Calls-tab row carries the warning dot for a peer whose stored flag is true, and — being one
/// VoiceOver element that ignores its children — reads it as the label's last phrase; a false flag changes nothing
/// about the row.
final class CallHistoryScreenshotWarningTests: XCTestCase {
    private let presenter = CallHistoryPresenter(
        now: Date(timeIntervalSince1970: 1_800_000_000),
        calendar: {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
            return calendar
        }(),
        locale: Locale(identifier: "en_GB")
    )

    private func entry(allows: Bool) -> CallHistoryEntry {
        CallHistoryEntry(
            id: "call",
            conversationID: "mara",
            title: "Mara Okafor",
            direction: .incoming,
            video: false,
            startedAt: 1_800_000_000_000,
            connectedAt: nil,
            endedAt: nil,
            outcome: .missed,
            peerAllowsScreenshots: allows
        )
    }

    func testAFlaggedPeersRowDrawsTheDotAndReadsIt() {
        let row = presenter.row(for: entry(allows: true))
        XCTAssertTrue(row.allowsScreenshots)
        XCTAssertEqual(row.accessibilityLabel, "Mara Okafor, Missed voice call, 08:00, Allows screenshots")
    }

    func testAnUnflaggedPeersRowIsUnchanged() {
        let row = presenter.row(for: entry(allows: false))
        XCTAssertFalse(row.allowsScreenshots)
        XCTAssertEqual(row.accessibilityLabel, "Mara Okafor, Missed voice call, 08:00")
    }
}
