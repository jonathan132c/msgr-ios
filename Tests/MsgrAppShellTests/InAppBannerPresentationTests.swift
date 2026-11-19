import Foundation
@testable import MsgrAppShell
import MsgrDesign
import MsgrStorage
import SwiftUI
import XCTest

final class InAppBannerPresentationTests: XCTestCase {
    func testPresenterUsesOnlyPermittedTextAndTrimsTheName() {
        let message = InAppBannerMessage(
            messageID: "m", conversationID: "c", title: "  Mara Okafor  ", preview: "Coffee?"
        )
        let full = InAppBannerPresenter.presentation(message, count: 2, previewsOn: true)
        XCTAssertEqual(full.title, "Mara Okafor")
        XCTAssertEqual(full.openLabel, "Open Mara Okafor")
        XCTAssertEqual(full.body, "2 new messages · Coffee?")
        let hidden = InAppBannerPresenter.presentation(message, count: 2, previewsOn: false)
        XCTAssertEqual(hidden.announcement, "Mara Okafor. 2 new messages")
        XCTAssertFalse(hidden.announcement.contains("Coffee"))
        let speech = InAppBannerPresenter.speech(hidden)
        XCTAssertEqual(String(speech.characters), "Mara Okafor. 2 new messages")
        XCTAssertEqual(speech.runs.count, 1)
        XCTAssertEqual(speech.accessibilitySpeechAnnouncementPriority, .low)
    }

    func testGenericMessageAndUnknownName() {
        let message = InAppBannerMessage(messageID: "m", conversationID: "c", title: " \n ")
        let value = InAppBannerPresenter.presentation(message, count: 1, previewsOn: true)
        XCTAssertEqual(value.title, "Unknown")
        XCTAssertEqual(value.body, "New message")
    }

    func testPhoneDesignTokensKeepArtworkSeparateFromHitTarget() {
        XCTAssertEqual(InAppBannerMetric.sideInset, 10)
        XCTAssertEqual(InAppBannerMetric.top, 54)
        XCTAssertEqual(InAppBannerMetric.corner, 22)
        XCTAssertEqual(InAppBannerMetric.avatar, 40)
        XCTAssertEqual(InAppBannerMetric.closeArtwork, 36)
        XCTAssertGreaterThanOrEqual(MsgrMetric.minHitTarget, 44)
        XCTAssertEqual(InAppBannerMetric.entrySeconds, 0.320)
        XCTAssertEqual(InAppBannerMetric.entryControlX1, 0.2)
        XCTAssertEqual(InAppBannerMetric.entryControlY1, 0.9)
        XCTAssertEqual(InAppBannerMetric.entryControlX2, 0.3)
        XCTAssertEqual(InAppBannerMetric.entryControlY2, 1.2)
    }
}
