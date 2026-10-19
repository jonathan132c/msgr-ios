@testable import MsgrCallFeature
import MsgrCore
import MsgrDesign
import SwiftUI
import XCTest

/// MSGR-8.3-IOS: the call screen's values are the Call.dc.html artboard's, through MsgrDesign tokens only.
final class CallStyleTests: XCTestCase {
    func testTheArtboardsColors() {
        XCTAssertEqual(CallStyle.screenBackground, MsgrColor.callBackground)
        XCTAssertEqual(CallStyle.status, MsgrColor.accent)
        XCTAssertEqual(CallStyle.barFill, MsgrColor.surface)
        XCTAssertEqual(CallStyle.controlFill, MsgrColor.surface2)
        XCTAssertEqual(CallStyle.selfTileFill, MsgrColor.surface2)
        XCTAssertEqual(CallStyle.endFill, MsgrColor.warn)
        XCTAssertEqual(CallStyle.endForeground, MsgrColor.onWarn)
        XCTAssertEqual(CallStyle.captionFill, MsgrColor.callCaption)
        XCTAssertNotEqual(MsgrColor.callBackground, MsgrColor.background, "the call backdrop is darker than the app's")
    }

    func testTheArtboardsSizesAndHitTargets() {
        XCTAssertEqual(CallStyle.controlSize, 52)
        XCTAssertGreaterThanOrEqual(CallStyle.controlSize, MsgrMetric.minHitTarget)
        XCTAssertEqual(CallStyle.controlCornerRadius, 18)
        XCTAssertEqual(CallStyle.barCornerRadius, 26)
        XCTAssertEqual(CallStyle.tileCornerRadius, 22)
        XCTAssertEqual(CallStyle.initialsSize, 34)
        XCTAssertEqual(CallStyle.titleSize, 20)
        XCTAssertEqual(CallStyle.captionHeight, 24)
        XCTAssertEqual(CallStyle.headerHeight, 52)
    }

    func testThePeerTileUsesTheConversationsAvatarTint() {
        for index in 0 ..< MsgrColor.avatarTints.count {
            XCTAssertEqual(CallStyle.peerTint(index: index).background, MsgrColor.avatarTints[index].background)
        }
        XCTAssertEqual(
            CallStyle.peerTint(index: MsgrColor.avatarTints.count).background,
            MsgrColor.avatarTints[0].background,
            "the tint index wraps"
        )
    }

    func testTheCopy() {
        XCTAssertEqual(CallPresenter.muteLabel, "Mute microphone")
        XCTAssertEqual(CallPresenter.endLabel, "End")
        XCTAssertEqual(CallPresenter.cameraOff, "Camera off")
        XCTAssertEqual(CallPresenter.stateText(phase: .connected, elapsedSeconds: 3725), "1:02:05")
        XCTAssertEqual(CallPresenter.stateText(phase: .outgoingRinging, elapsedSeconds: nil), "Calling…")
    }
}
