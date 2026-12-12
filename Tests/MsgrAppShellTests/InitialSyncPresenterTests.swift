@testable import MsgrAppShell
import MsgrDesign
import XCTest

/// MSGR-32.13-IOS: the overlay's copy is exactly the ticket's, and its style maps only to MsgrDesign tokens.
final class InitialSyncPresenterTests: XCTestCase {
    func testTheTitleIsExactlyTheTicketsAndTheAnnouncementReadsIt() {
        XCTAssertEqual(InitialSyncPresenter.title, "Syncing with your phone")
        XCTAssertEqual(InitialSyncPresenter.announcement, "Syncing with your phone")
    }

    func testTheProgressLineWaitsThenCountsParts() {
        XCTAssertEqual(
            InitialSyncPresenter.progress(.syncing(received: 0, total: 0)),
            "Waiting for your phone. Keep it nearby and online."
        )
        XCTAssertEqual(InitialSyncPresenter.progress(.syncing(received: 2, total: 5)), "Received 2 of 5 parts")
        XCTAssertEqual(InitialSyncPresenter.progress(.checking), "")
        XCTAssertEqual(InitialSyncPresenter.progress(.complete), "")
    }

    func testTheStyleMapsOnlyToExistingTokens() {
        XCTAssertEqual(InitialSyncStyle.background, MsgrColor.background)
        XCTAssertEqual(InitialSyncStyle.progressInk, MsgrColor.muted)
        XCTAssertEqual(InitialSyncStyle.spinnerTint, MsgrColor.accent)
        XCTAssertEqual(InitialSyncStyle.spacing, MsgrMetric.deviceLinkTextGap)
        XCTAssertEqual(InitialSyncStyle.horizontalPadding, MsgrMetric.deviceLinkPageHorizontal)
        XCTAssertEqual(InitialSyncStyle.maxWidth, MsgrMetric.deviceLinkTextMaxWidth)
    }
}
