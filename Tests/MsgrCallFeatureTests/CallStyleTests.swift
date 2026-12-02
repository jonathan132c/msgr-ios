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
        // MSGR-27.12-IOS: an inactive control is a secondary control on the neutral fade, flat `surface2` disabled.
        XCTAssertEqual(CallStyle.controlFill, MsgrNeutralFill(disabled: MsgrColor.surface2))
        XCTAssertEqual(CallStyle.controlFill.fill(isEnabled: true), .fade(MsgrColor.neutralFade))
        XCTAssertEqual(CallStyle.selfTileFill, MsgrColor.surface2)
        // MSGR-27.8-IOS: End / Decline is a destructive fill, so it takes the shared warn fade under white text.
        XCTAssertEqual(CallStyle.endFill, MsgrColor.warnFade)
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

    /// MSGR-8.4-IOS: the video controls' copy (the artboard's "Turn camera on") and the self-view's tokens.
    func testTheVideoCopyAndSelfViewTokens() {
        XCTAssertEqual(CallPresenter.cameraLabel(.off), "Turn camera on")
        XCTAssertEqual(CallPresenter.cameraLabel(.denied), "Turn camera on")
        XCTAssertEqual(CallPresenter.cameraLabel(.on), "Turn camera off")
        XCTAssertEqual(CallPresenter.flipLabel, "Flip camera")
        XCTAssertEqual(CallPresenter.cameraValue(.on), "Camera on")
        XCTAssertEqual(CallPresenter.cameraValue(.off), "Camera off")
        XCTAssertEqual(CallPresenter.facingValue(.front), "Front camera")
        let ringing = CallPresenter.stateText(phase: .incomingRinging, elapsedSeconds: nil, isVideo: true)
        XCTAssertEqual(ringing, "Incoming video call")
        XCTAssertEqual(CallStyle.selfViewWidth, MsgrMetric.callSelfViewWidth)
        XCTAssertEqual(CallStyle.selfViewHeight, MsgrMetric.callSelfViewHeight)
        XCTAssertGreaterThanOrEqual(CallStyle.selfViewHeight, MsgrMetric.minHitTarget, "the self-view is draggable")
        XCTAssertEqual(CallStyle.selfViewBorder, MsgrColor.accent)
        XCTAssertEqual(CallStyle.selfViewInset, CallStyle.captionInset)
    }

    /// MSGR-8.6-IOS: the artboard's 44 pt Minimize call (chevron in the header's text color, `aria-label="Minimize
    /// call"`) and the accent active-call banner — the shared accent fade (MSGR-27.7-IOS) under `onAccent`, at least
    /// 44 pt tall. XCUITest cannot read a color, so the banner's fill is pinned here, property by property.
    func testTheMinimizeControlAndTheAccentActiveCallBanner() {
        XCTAssertEqual(CallStyle.minimizeSize, 44)
        XCTAssertGreaterThanOrEqual(CallStyle.minimizeSize, MsgrMetric.minHitTarget)
        XCTAssertEqual(CallStyle.minimizeIconSize, 22)
        XCTAssertEqual(CallStyle.minimizeForeground, MsgrColor.text)
        XCTAssertEqual(CallPresenter.minimizeLabel, "Minimize call")
        XCTAssertEqual(CallPresenter.returnToCallHint, "Return to call")

        XCTAssertEqual(CallStyle.bannerFill, MsgrColor.accentFade, "the active-call banner is not the accent fade")
        XCTAssertEqual(CallStyle.activeControlFill, MsgrColor.accentFade, "an active control is not the accent fade")
        XCTAssertEqual(CallStyle.bannerForeground, MsgrColor.onAccent)
        XCTAssertGreaterThanOrEqual(CallStyle.bannerHeight, MsgrMetric.minHitTarget)
    }

    /// MSGR-11.42-IOS: the self-view's VoiceOver action is presenter copy like every other label, and the artboard's
    /// tile caption keeps its values (only the self-view's chip is compact).
    func testTheSelfViewActionCopyAndTheCaptionLayouts() {
        XCTAssertEqual(CallPresenter.moveSelfViewLabel, "Move self-view")
        XCTAssertEqual(
            CallStyle.tileCaption,
            CallStyle.CaptionLayout(inset: CallStyle.captionInset, padding: CallStyle.captionPadding, minScale: 1)
        )
        XCTAssertFalse(CallStyle.tileCaption.shrinks, "the artboard's tile captions shrank")
        XCTAssertEqual(CallStyle.selfViewCaption.inset, MsgrMetric.callSelfViewCaptionInset)
        XCTAssertEqual(CallStyle.selfViewCaption.padding, MsgrMetric.callSelfViewCaptionPadding)
        XCTAssertEqual(CallStyle.selfViewCaption.minScale, MsgrMetric.callSelfViewCaptionMinScale)
        XCTAssertTrue(CallStyle.selfViewCaption.shrinks)
        XCTAssertNil(CallStyle.tileCaption.maxSize, "the artboard's tile captions stopped growing with Dynamic Type")
        XCTAssertEqual(CallStyle.selfViewCaption.maxSize, MsgrMetric.callSelfViewCaptionMaxSize)
        XCTAssertGreaterThan(MsgrMetric.callSelfViewCaptionMaxSize, CallStyle.captionSize, "the caption never grows")
        XCTAssertEqual(CallStyle.initialsMinScale, MsgrMetric.callTileInitialsMinScale)
    }

    /// MSGR-11.46-IOS: the banner's VoiceOver label says it is an active call, then names the peer; the state stays
    /// its value and "Return to call" its hint.
    func testTheActiveCallBannerLabelSaysItIsACall() {
        XCTAssertEqual(CallPresenter.bannerLabel(peerName: "Mara Okafor"), "Active call with Mara Okafor")
    }
}
