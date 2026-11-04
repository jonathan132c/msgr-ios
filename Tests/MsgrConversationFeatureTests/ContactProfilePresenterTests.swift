import Foundation
import MsgrConversationFeature
import MsgrDesign
import MsgrStorage
import XCTest

/// MSGR-18.2-IOS: the contact profile's copy and the snapshot mapping it reads.
final class ContactProfilePresenterTests: XCTestCase {
    func testTheBlockButtonNamesTheFirstNameAndFlipsWhenBlocked() {
        XCTAssertEqual(ContactProfilePresenter.blockButtonTitle(name: "Mara Okafor", isBlocked: false), "Block Mara")
        XCTAssertEqual(ContactProfilePresenter.blockButtonTitle(name: "Mara Okafor", isBlocked: true), "Unblock Mara")
        XCTAssertEqual(ContactProfilePresenter.blockButtonTitle(name: "Jonas", isBlocked: false), "Block Jonas")
        XCTAssertEqual(ContactProfilePresenter.blockConfirmTitle(name: "Mara Okafor"), "Block Mara?")
    }

    func testRowValues() {
        XCTAssertEqual(ContactProfilePresenter.timerValue(seconds: nil), "Off")
        XCTAssertEqual(ContactProfilePresenter.timerValue(seconds: 0), "Off")
        XCTAssertEqual(ContactProfilePresenter.timerValue(seconds: 604_800), "1 week")
        XCTAssertEqual(ContactProfilePresenter.timerValue(seconds: 28800), "8 hours")
        XCTAssertEqual(ContactProfilePresenter.verifyValue(isVerified: true), "Verified")
        XCTAssertEqual(ContactProfilePresenter.verifyValue(isVerified: false), "Not verified")
        XCTAssertEqual(ContactProfilePresenter.muteValue(isMuted: true), "On")
        XCTAssertEqual(ContactProfilePresenter.muteValue(isMuted: false), "Off")
    }

    func testTheRowTitlesAreTheArtboardsAndReuseTheExistingScreensNames() {
        XCTAssertEqual(ContactProfilePresenter.profileNameTitle, "Profile name")
        XCTAssertEqual(ContactProfilePresenter.usernameTitle, "Username")
        XCTAssertEqual(ContactProfilePresenter.disappearingTitle, "Disappearing messages")
        XCTAssertEqual(ContactProfilePresenter.verifyTitle, "Verify safety number")
        XCTAssertEqual(ContactProfilePresenter.muteTitle, "Mute notifications")
        XCTAssertEqual(
            [ContactProfilePresenter.message, ContactProfilePresenter.voice, ContactProfilePresenter.video],
            ["Message", "Voice", "Video"]
        )
        XCTAssertEqual(ContactProfilePresenter.openContactProfile, "Open contact profile")
    }

    func testABlankOrUnknownProfileValueHidesItsRow() {
        XCTAssertNil(ContactProfilePresenter.rowValue(nil))
        XCTAssertNil(ContactProfilePresenter.rowValue("   "))
        XCTAssertEqual(ContactProfilePresenter.rowValue("mara.42"), "mara.42")
    }

    func testTheHeaderCarriesTheSnapshotsContactDetails() {
        let presenter = ConversationPresenter(
            calendar: Calendar(identifier: .gregorian),
            locale: Locale(identifier: "en")
        )
        let snapshot = ConversationSnapshot(
            id: "c1",
            title: "Mara Okafor",
            isVerified: false,
            timerSeconds: 3600,
            typingSince: nil,
            messages: [],
            isBlocked: true,
            isMuted: true,
            profileName: "Mara Okafor",
            username: "mara.42"
        )

        XCTAssertEqual(
            presenter.header(for: snapshot).contact,
            ContactProfileDetails(
                profileName: "Mara Okafor",
                username: "mara.42",
                timerSeconds: 3600,
                isMuted: true,
                isBlocked: true
            )
        )
    }

    func testAGroupHasNoProfileNameOrUsername() {
        let snapshot = ConversationSnapshot(
            id: "g1",
            title: "Tenants Union",
            isVerified: false,
            timerSeconds: nil,
            typingSince: nil,
            messages: [],
            isGroup: true,
            profileName: "Someone",
            username: "someone.01"
        )
        let details = ContactProfileDetails(snapshot: snapshot)
        XCTAssertNil(details.profileName)
        XCTAssertNil(details.username)
    }
}

/// MSGR-18.2-IOS: every visual value of the contact profile maps to a MsgrDesign token, and every row and button is at
/// least 44 pt tall.
final class ContactProfileStyleTests: XCTestCase {
    func testEveryRowAndButtonIsAtLeast44Points() {
        XCTAssertGreaterThanOrEqual(ContactProfileStyle.minHitTarget, 44)
        for (name, height) in [
            ("row", ContactProfileStyle.rowHeight),
            ("action", ContactProfileStyle.actionHeight),
            ("block", ContactProfileStyle.blockHeight),
            ("header", ContactProfileStyle.headerHeight),
        ] {
            XCTAssertGreaterThanOrEqual(height, 44, name)
        }
    }

    func testTheValuesAreTheTokens() {
        XCTAssertEqual(ContactProfileStyle.screenBackground, MsgrColor.background)
        XCTAssertEqual(ContactProfileStyle.cardFill, MsgrColor.surface)
        XCTAssertEqual(ContactProfileStyle.rowLabel, MsgrColor.text)
        XCTAssertEqual(ContactProfileStyle.rowValue, MsgrColor.muted)
        XCTAssertEqual(ContactProfileStyle.verified, MsgrColor.accent)
        XCTAssertEqual(ContactProfileStyle.blockFill, MsgrColor.dangerSurface)
        XCTAssertEqual(ContactProfileStyle.blockForeground, MsgrColor.warn)
        XCTAssertEqual(ContactProfileStyle.usernameSize, MsgrMetric.settingsValueMonoSize)
    }

    func testVerifiedReadsAccentAndNotVerifiedReadsMuted() {
        XCTAssertEqual(ContactProfileStyle.verifyValueColor(isVerified: true), MsgrColor.accent)
        XCTAssertEqual(ContactProfileStyle.verifyValueColor(isVerified: false), MsgrColor.muted)
    }

    func testTheAvatarIsALargeRoundedSquareOnTheAccentDimFill() {
        XCTAssertEqual(ContactProfileStyle.avatarSize, MsgrMetric.contactProfileAvatarSize)
        XCTAssertGreaterThan(ContactProfileStyle.avatarSize, MsgrMetric.groupAvatarSize, "not a large avatar")
        XCTAssertLessThan(
            ContactProfileStyle.avatarCornerRadius,
            ContactProfileStyle.avatarSize / 2,
            "a circle, not a rounded square"
        )
        XCTAssertEqual(ContactProfileStyle.initialsTint.background, MsgrColor.avatarTints[0].background)
        XCTAssertEqual(ContactProfileStyle.initialsTint.foreground, MsgrColor.accent)
    }
}
