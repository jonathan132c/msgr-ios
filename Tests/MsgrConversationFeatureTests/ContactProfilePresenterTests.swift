import Foundation
@testable import MsgrConversationFeature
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

    /// Mute only stores the flag, so while it is On the profile says notifications still arrive; nothing while Off.
    func testTheMuteNoteNeverPromisesSilence() {
        XCTAssertEqual(
            ContactProfilePresenter.muteNote(name: "Mara Okafor", isMuted: true),
            "Notifications from Mara still arrive for now."
        )
        XCTAssertNil(ContactProfilePresenter.muteNote(name: "Mara Okafor", isMuted: false))
    }

    /// The screens the profile pushes go Back to the profile, and their Back says so.
    func testThePushedScreensBackLabelNamesTheProfile() {
        XCTAssertEqual(ContactProfilePresenter.pushedScreenBackLabel, "Back to contact profile")
        XCTAssertEqual(TimerPresenter.backToContactProfile, "Back to contact profile")
        XCTAssertEqual(ContactProfilePresenter.backLabel, "Back to conversation", "the profile's own Back")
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

    /// A row that cannot act (Disappearing messages in a request or a blocked chat) has a muted title.
    func testADisabledRowsTitleIsMuted() {
        XCTAssertEqual(ContactProfileStyle.rowLabelColor(isDisabled: false), MsgrColor.text)
        XCTAssertEqual(ContactProfileStyle.rowLabelColor(isDisabled: true), MsgrColor.muted)
    }

    func testTheAvatarIsALargeRoundedSquare() {
        XCTAssertEqual(ContactProfileStyle.avatarSize, MsgrMetric.contactProfileAvatarSize)
        XCTAssertGreaterThan(ContactProfileStyle.avatarSize, MsgrMetric.groupAvatarSize, "not a large avatar")
        XCTAssertLessThan(
            ContactProfileStyle.avatarCornerRadius,
            ContactProfileStyle.avatarSize / 2,
            "a circle, not a rounded square"
        )
    }

    /// MSGR-11.93-IOS: both initials colors follow the header, including wrapped and negative indices.
    func testTheInitialsTileUsesTheConversationsOwnTint() {
        let tints = MsgrColor.avatarTints
        let count = tints.count
        XCTAssertGreaterThan(count, 1, "a single tint cannot tell a fixed tile from the conversation's own")
        for (index, expectedIndex) in [
            (0, 0),
            (1, 1),
            (count - 1, count - 1),
            (count, 0),
            (count + 1, 1),
            (-1, count - 1),
        ] {
            let profile = ContactProfileStyle.initialsTint(index: index)
            let header = ConversationStyle.tint(index: index)
            XCTAssertEqual(profile.background, header.background, "index \(index): fill differs from the header's")
            XCTAssertEqual(profile.foreground, header.foreground, "index \(index): ink differs from the header's")
            XCTAssertEqual(profile.background, tints[expectedIndex].background, "index \(index): incorrect fill")
            XCTAssertEqual(profile.foreground, tints[expectedIndex].foreground, "index \(index): incorrect ink")
        }
        // Index 0 keeps the existing accent foreground.
        XCTAssertEqual(ContactProfileStyle.initialsTint(index: 0).foreground, MsgrColor.accent)
    }
}
