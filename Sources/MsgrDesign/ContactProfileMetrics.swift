import CoreGraphics

/// The contact profile's sizes (MSGR-18.2-IOS, the Contact info artboard of the ticket's design of record,
/// https://claude.ai/artifact/JFYEPyG36XYffcSr2oavRU). Only the values no existing token covers live here: the screen
/// otherwise reuses the Group info and settings tokens (cards, rows, action tiles, the destructive button). The lane
/// could not render the artboard, so these follow the ticket's text ("a large rounded-square avatar") on the existing
/// avatar proportions (the conversation header's 36 / 13 and Group info's 72 / 22 tiles). They are UNVERIFIED against
/// the artboard (this ticket's design review was skipped: the reference has no fetch / verify path) and need a human
/// design pass. Colors stay in Tokens.swift.
///
/// MSGR-11.93-IOS declines the hero-metrics nit: the artboard reference has no fetch / verify path in this lane,
/// and no repository design source specifies these sizes. The five hero values remain unchanged until a human
/// design pass supplies measurements; changing them without a cited design source would add another guess.
public extension MsgrMetric {
    /// Side of the contact's large rounded-square avatar.
    static let contactProfileAvatarSize: CGFloat = 96
    /// Its corner radius (a rounded square, not a circle).
    static let contactProfileAvatarCornerRadius: CGFloat = 30
    /// Its initials (Bricolage 700).
    static let contactProfileAvatarTextSize: CGFloat = 32
    /// Gap between the avatar and the name line under it.
    static let contactProfileHeroGap: CGFloat = 12
    /// Gap between the screen's blocks (hero, actions, the two cards, the destructive button).
    static let contactProfileScreenGap: CGFloat = 16

    // MARK: MSGR-18.5-IOS — the Nickname row and sheet

    /// The Nickname row's leading pencil glyph.
    static let contactProfileNicknameIconSize: CGFloat = 18
    /// Gap between the Nickname row's text and its secondary line ("Only you see this").
    static let contactProfileNicknameLineGap: CGFloat = 2
    /// Gap between the nickname sheet's blocks (title, copy, field, preview, buttons).
    static let contactProfileNicknameSheetGap: CGFloat = 16
    /// The nickname field's height (at least the 44 pt hit target) and its border while focused / at rest.
    static let contactProfileNicknameFieldHeight: CGFloat = 48
    static let contactProfileNicknameFocusBorder: CGFloat = 2
    static let contactProfileNicknameRestBorder: CGFloat = 1
    /// The preview card's initials tile (the chat list row's avatar size) and its initials.
    static let contactProfileNicknamePreviewAvatarSize = avatarSize
    static let contactProfileNicknamePreviewRadius = avatarCornerRadius
    static let contactProfileNicknamePreviewTextSize = bodySize
    static let contactProfileNicknamePreviewNameSize = rowNameSize
    /// The sheet's primary button height.
    static let contactProfileNicknameButtonHeight: CGFloat = 52
}
