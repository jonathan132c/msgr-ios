import MsgrConversationFeature
import MsgrDesign
import XCTest

/// MSGR-18.5-IOS: the nickname copy and the nickname sheet's style tokens, pinned as the screen reads them.
final class ContactProfileNicknamePresenterTests: XCTestCase {
    func testTheRowReadsTheNicknameOrOffersOne() {
        XCTAssertEqual(ContactProfilePresenter.nicknameRowTitle(nickname: "Mars"), "Nickname: Mars")
        XCTAssertEqual(ContactProfilePresenter.nicknameRowTitle(nickname: nil), "Add nickname")
        XCTAssertEqual(ContactProfilePresenter.nicknameRowTitle(nickname: "  "), "Add nickname")
        XCTAssertEqual(ContactProfilePresenter.nicknameRowDetail, "Only you see this")
    }

    func testTheSubtitleNamesTheProfileNameElseTheUsername() {
        XCTAssertEqual(
            ContactProfilePresenter.nicknameSubtitle(nickname: "Mars", profileName: "Mara Okafor", username: "mara.42"),
            "Nickname · profile name Mara Okafor"
        )
        XCTAssertEqual(
            ContactProfilePresenter.nicknameSubtitle(nickname: "Mars", profileName: nil, username: "mara.42"),
            "Nickname · username mara.42"
        )
        XCTAssertEqual(
            ContactProfilePresenter.nicknameSubtitle(nickname: "Mars", profileName: nil, username: nil),
            "Nickname"
        )
        XCTAssertNil(ContactProfilePresenter.nicknameSubtitle(nickname: nil, profileName: "Mara", username: nil))
    }

    func testTheSheetCopy() {
        XCTAssertEqual(
            ContactProfilePresenter.nicknameSheetTitle(profileName: nil, username: "mara.42", displayedName: "Mars"),
            "Nickname for mara.42"
        )
        XCTAssertEqual(ContactProfilePresenter.nicknameFieldLabel, "NICKNAME")
        XCTAssertEqual(ContactProfilePresenter.nicknamePreviewTitle, "Preview in your chat list")
        XCTAssertEqual(ContactProfilePresenter.saveNickname, "Save nickname")
        XCTAssertEqual(ContactProfilePresenter.cancelNickname, "Cancel")
        XCTAssertEqual(ContactProfilePresenter.removeNickname, "Remove nickname")
        XCTAssertEqual(ContactProfilePresenter.nicknameCounter(draft: ""), "0/32")
        XCTAssertEqual(ContactProfilePresenter.nicknameCounter(draft: "🇳🇬🇳🇬"), "2/32")
    }

    func testSaveNeedsAChangedNonBlankNickname() {
        XCTAssertTrue(ContactProfilePresenter.canSaveNickname(draft: "Mars", stored: nil))
        XCTAssertTrue(ContactProfilePresenter.canSaveNickname(draft: "Marz", stored: "Mars"))
        XCTAssertFalse(ContactProfilePresenter.canSaveNickname(draft: " Mars ", stored: "Mars"))
        XCTAssertFalse(ContactProfilePresenter.canSaveNickname(draft: "   ", stored: nil))
        XCTAssertFalse(ContactProfilePresenter.canSaveNickname(draft: "", stored: "Mars"))
    }

    func testThePreviewShowsWhatTheChatListWouldShow() {
        XCTAssertEqual(
            ContactProfilePresenter.nicknamePreviewName(
                draft: " Mars ", profileName: "Mara Okafor", username: nil, displayedName: "Mara Okafor"
            ),
            "Mars"
        )
        XCTAssertEqual(
            ContactProfilePresenter.nicknamePreviewName(
                draft: "", profileName: "Mara Okafor", username: nil, displayedName: "Mars"
            ),
            "Mara Okafor"
        )
    }

    func testTheSafetyNumberCopy() {
        XCTAssertEqual(
            SafetyNumberPresenter.explanation(name: "Mars"),
            "Compare this with Mars's screen, or scan their code, to confirm nobody is between you."
        )
        XCTAssertEqual(
            SafetyNumberPresenter.nicknameNote(nickname: "Mars", sharedName: "Mara Okafor"),
            "Mars is your nickname for Mara Okafor."
        )
        XCTAssertNil(SafetyNumberPresenter.nicknameNote(nickname: nil, sharedName: "Mara Okafor"))
        XCTAssertEqual(
            SafetyNumberPresenter.verifiedFootnote(name: "Mars"),
            "A check shows next to Mars in your chats."
        )
    }

    func testEveryNicknameVisualValueIsADesignToken() {
        XCTAssertEqual(ContactProfileStyle.fieldFocusBorder, MsgrColor.accent)
        XCTAssertEqual(ContactProfileStyle.fieldBorder(isFocused: true), MsgrColor.accent)
        XCTAssertEqual(ContactProfileStyle.fieldBorder(isFocused: false), MsgrColor.border)
        XCTAssertEqual(ContactProfileStyle.removeForeground, MsgrColor.warn)
        XCTAssertEqual(ContactProfileStyle.primaryColors(isEnabled: true).fill, MsgrColor.accent)
        XCTAssertEqual(ContactProfileStyle.primaryColors(isEnabled: false).fill, MsgrColor.surface2)
        XCTAssertEqual(ContactProfileStyle.fieldHeight, MsgrMetric.contactProfileNicknameFieldHeight)
        XCTAssertGreaterThanOrEqual(ContactProfileStyle.fieldHeight, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(ContactProfileStyle.buttonHeight, MsgrMetric.minHitTarget)
        XCTAssertEqual(ContactProfileStyle.previewAvatarSize, MsgrMetric.contactProfileNicknamePreviewAvatarSize)
        XCTAssertEqual(ContactProfileStyle.previewAvatarSize, MsgrMetric.avatarSize)
        XCTAssertEqual(ContactProfileStyle.previewAvatarRadius, MsgrMetric.avatarCornerRadius)
        XCTAssertEqual(ContactProfileStyle.previewAvatarTextSize, MsgrMetric.bodySize)
        XCTAssertEqual(ContactProfileStyle.previewNameSize, MsgrMetric.rowNameSize)
    }
}
