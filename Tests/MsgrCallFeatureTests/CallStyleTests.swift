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

    // MARK: Regular width (MSGR-32.9-IOS, design/msgr/iPadCall.dc.html)

    /// Every regular value is the artboard's literal number, reached through its MsgrMetric token.
    func testTheRegularLayoutSizesAreTheArtboardsLiterals() {
        typealias Regular = CallStyle.Regular
        XCTAssertEqual(
            [Regular.screenTop, Regular.screenSide, Regular.screenBottom, Regular.screenGap],
            [24, 24, 20, 16]
        )
        XCTAssertEqual(Regular.screenTop, MsgrMetric.callRegularScreenTop)
        XCTAssertEqual([Regular.headerHeight, Regular.headerGap], [56, 12])
        XCTAssertEqual([Regular.backSize, Regular.backCornerRadius, Regular.backIconSize], [44, 15, 22])
        XCTAssertGreaterThanOrEqual(Regular.backSize, MsgrMetric.minHitTarget)
        XCTAssertEqual([Regular.titleSize, Regular.titleGap, Regular.statusSize], [22, 2, 13])
        XCTAssertEqual([Regular.statusGap, Regular.lockSize], [6, 14])
        XCTAssertEqual([Regular.tileGap, Regular.tileCornerRadius], [16, 24])
        XCTAssertEqual(
            [Regular.initialsBoxSize, Regular.initialsBoxCornerRadius, Regular.initialsSize],
            [96, 32, 30]
        )
        XCTAssertEqual(
            [Regular.captionInset, Regular.captionHeight, Regular.captionPadding, Regular.captionCornerRadius],
            [14, 30, 12, 15]
        )
        XCTAssertEqual([Regular.captionGap, Regular.captionIconSize], [6, 14])
        XCTAssertEqual(
            [Regular.barPadding, Regular.barGap, Regular.barCornerRadius, Regular.barBorderWidth],
            [10, 10, 30, 1]
        )
        XCTAssertEqual([Regular.controlSize, Regular.controlCornerRadius, Regular.controlIconSize], [56, 20, 24])
        XCTAssertEqual([Regular.dividerWidth, Regular.dividerHeight, Regular.dividerMargin], [1, 32, 4])
        XCTAssertEqual([Regular.leaveWidth, Regular.leaveHeight, Regular.leaveIconSize], [88, 56, 26])
        XCTAssertGreaterThanOrEqual(Regular.leaveWidth, MsgrMetric.minHitTarget)
        XCTAssertEqual(CallStyle.controlSize, 52, "a compact value moved")
    }

    func testTheRegularColorsAreTheArtboardsTokens() {
        typealias Regular = CallStyle.Regular
        XCTAssertEqual(Regular.screenBackground, MsgrColor.callBackground)
        XCTAssertEqual(Regular.backFill, MsgrNeutralFill(disabled: MsgrColor.surface2))
        XCTAssertEqual(Regular.statusForeground, MsgrColor.muted)
        XCTAssertEqual(Regular.initialsBoxFill, MsgrColor.background)
        XCTAssertEqual(Regular.captionFill, MsgrColor.background)
        XCTAssertEqual(Regular.selfTileFill, MsgrColor.surface)
        XCTAssertEqual(Regular.barFill, MsgrColor.surface)
        XCTAssertEqual(Regular.barBorder, MsgrColor.border)
        XCTAssertEqual(Regular.dividerColor, MsgrColor.border)
        XCTAssertEqual(Regular.leaveFill, MsgrColor.warnFade)
        XCTAssertEqual(Regular.leaveForeground, MsgrColor.onWarn)
    }

    /// Toggled controls (muted, camera off, Accept) take the accent fade under `onAccent`; the rest the neutral fade.
    func testARegularControlIsTheAccentFadeOnlyWhileToggled() {
        typealias Regular = CallStyle.Regular
        XCTAssertEqual(Regular.controlFill(toggled: true), .toggled(MsgrColor.accentFade))
        XCTAssertEqual(Regular.controlFill(toggled: false), .rest(MsgrNeutralFill(disabled: MsgrColor.surface2)))
        XCTAssertNotEqual(Regular.controlFill(toggled: true), Regular.controlFill(toggled: false))
        XCTAssertEqual(Regular.controlForeground(toggled: true), MsgrColor.onAccent)
        XCTAssertEqual(Regular.controlForeground(toggled: false), MsgrColor.text)
    }

    func testTheRegularCopyAndStatusLine() {
        XCTAssertEqual(CallPresenter.backToChatLabel, "Back to chat")
        XCTAssertEqual(CallPresenter.callControlsLabel, "Call controls")
        XCTAssertEqual(CallPresenter.leaveCallLabel, "Leave call")
        XCTAssertEqual(CallPresenter.regularMuteLabel, "Mute")
        XCTAssertEqual(CallPresenter.regularUnmuteLabel, "Unmute")
        XCTAssertEqual(CallPresenter.moreOptionsLabel, "More call options")
        XCTAssertEqual(CallPresenter.mutedLabel, "Muted")
        XCTAssertEqual(CallPresenter.selfInitials, "Y")
        XCTAssertEqual(CallPresenter.encryptedPrefix, "End-to-end encrypted")
        let status = CallPresenter.regularStatusText
        XCTAssertEqual(status(.outgoingRinging, nil, false), "End-to-end encrypted · Calling…")
        XCTAssertEqual(status(.incomingRinging, nil, false), "End-to-end encrypted · Incoming voice call")
        XCTAssertEqual(status(.incomingRinging, nil, true), "End-to-end encrypted · Incoming video call")
        XCTAssertEqual(status(.connecting, nil, true), "End-to-end encrypted · Connecting…")
        XCTAssertEqual(status(.connected, 1458, true), "End-to-end encrypted · 24:18")
        XCTAssertEqual(status(.ended, nil, false), "End-to-end encrypted · Call ended")
        // The compact copy is unchanged.
        XCTAssertEqual(CallPresenter.muteLabel, "Mute microphone")
        XCTAssertEqual(CallPresenter.endLabel, "End")
    }

    /// MSGR-11.249-IOS: the mono face is the running duration's alone; "Calling…", "Connecting…" and "Call ended" are
    /// prose in the body face. (The measured widths with the real fonts are CallScreenRegularTests, app-hosted.)
    func testOnlyTheRunningDurationTakesTheMonoFace() {
        typealias Regular = CallStyle.Regular
        XCTAssertNotEqual(Regular.durationFont, Regular.statusFont, "the two faces are the same font")
        XCTAssertEqual(Regular.stateFont(for: .connected), Regular.durationFont)
        for phase in [CallPhase.outgoingRinging, .incomingRinging, .connecting, .ended] {
            XCTAssertEqual(Regular.stateFont(for: phase), Regular.statusFont, "\(phase) is not set in the body face")
        }
    }

    /// MSGR-11.249-IOS: the own tile's initials are the profile name's, and "Y" only without a usable one.
    func testMyInitialsComeFromMyProfileName() {
        XCTAssertEqual(CallPresenter.ownInitials(profileName: "Jonas Berg"), "JB")
        XCTAssertEqual(CallPresenter.ownInitials(profileName: "Jonas"), "JO")
        XCTAssertEqual(CallPresenter.ownInitials(profileName: "  jonas   berg "), "JB")
        XCTAssertEqual(CallPresenter.ownInitials(profileName: "  "), "Y")
        XCTAssertEqual(CallPresenter.ownInitials(profileName: ""), "Y")
        XCTAssertEqual(CallPresenter.ownInitials(profileName: nil), "Y")
    }
}
