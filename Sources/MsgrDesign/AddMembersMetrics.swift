import CoreGraphics

/// The Add members screen's sizes (design/msgr/AddMembers.dc.html, MSGR-6.5-IOS). Its colors are the palette's
/// existing tokens in Tokens.swift (every hex the artboard spells is already there); these live beside it only to keep
/// that file within the length limit.
public extension MsgrMetric {
    /// The title (`h1`: Bricolage 700, `font-size: 24px`).
    static let addMembersTitleSize: CGFloat = 24
    /// Gap between the header's back button and the title block (`gap: 4px`).
    static let addMembersHeaderGap: CGFloat = 4
    /// Top padding above the search field (`padding: 10px 20px 0`).
    static let addMembersSearchTopPadding: CGFloat = 10
    /// Corner radius of the search field (`border-radius: 14px`).
    static let addMembersSearchCornerRadius: CGFloat = 14
    /// Top padding above the chip row (`padding: 12px 20px 0`).
    static let addMembersChipRowTopPadding: CGFloat = 12
    /// Leading padding inside a chip, before its tile (`padding: 0 10px 0 4px`).
    static let addMembersChipLeadingPadding: CGFloat = 4
    /// Trailing padding inside a chip, after its ✕ (`padding: 0 10px 0 4px`).
    static let addMembersChipTrailingPadding: CGFloat = 10
    /// Side of a chip's initials tile (`28px`).
    static let addMembersChipAvatarSize: CGFloat = 28
    /// Corner radius of a chip's initials tile (`border-radius: 10px`).
    static let addMembersChipAvatarCornerRadius: CGFloat = 10
    /// A chip's initials (`font-size: 12px`, weight 600).
    static let addMembersChipAvatarTextSize: CGFloat = 12
    /// A chip's name (`font-size: 14px`).
    static let addMembersChipTextSize: CGFloat = 14
    /// Side of a chip's ✕ (`14px`).
    static let addMembersChipCloseSize: CGFloat = 14
    /// The tab control's outer top margin (`margin: 14px 20px 6px`).
    static let addMembersTabsTopMargin: CGFloat = 14
    /// The tab control's outer bottom margin.
    static let addMembersTabsBottomMargin: CGFloat = 6
    /// Padding inside the tab control (the artboard's 4 px; 2 px here so each tab reaches `minHitTarget` while the
    /// control keeps the artboard's 48 pt height).
    static let addMembersTabsPadding: CGFloat = 2
    /// Corner radius of the tab control (`border-radius: 16px`).
    static let addMembersTabsCornerRadius: CGFloat = 16
    /// Corner radius of one tab (`border-radius: 12px`).
    static let addMembersTabCornerRadius: CGFloat = 12
    /// Gap between the two tabs (`gap: 4px`).
    static let addMembersTabGap: CGFloat = 4
    /// Height of a person row (`height: 64px`).
    static let addMembersRowHeight: CGFloat = 64
    /// Side of a row's initials tile (`44px`).
    static let addMembersAvatarSize: CGFloat = 44
    /// Corner radius of a row's initials tile (`border-radius: 14px`).
    static let addMembersAvatarCornerRadius: CGFloat = 14
    /// Gap between a row's name and its line (`gap: 2px`).
    static let addMembersRowLineGap: CGFloat = 2
    /// Side of a row's checkbox (`24px`).
    static let addMembersCheckboxSize: CGFloat = 24
    /// Corner radius of a row's checkbox (`border-radius: 8px`).
    static let addMembersCheckboxCornerRadius: CGFloat = 8
    /// Stroke of a row's checkbox (`2px solid`).
    static let addMembersCheckboxBorder: CGFloat = 2
    /// Side of the checkbox's tick (`16px`).
    static let addMembersCheckSize: CGFloat = 16
    /// A member row's opacity (`opacity: 0.55`).
    static let addMembersMemberOpacity: CGFloat = 0.55
    /// Vertical margin of the empty-search line (`margin: 24px 20px`).
    static let addMembersEmptyMargin: CGFloat = 24
    /// Top margin of the contacts footnote (`margin: 8px 20px 16px`).
    static let addMembersFootnoteTopMargin: CGFloat = 8
    /// Bottom margin of the contacts footnote.
    static let addMembersFootnoteBottomMargin: CGFloat = 16
    /// Top padding of the footer (`padding: 12px 20px 28px`).
    static let addMembersFooterTopPadding: CGFloat = 12
    /// Bottom padding of the footer.
    static let addMembersFooterBottomPadding: CGFloat = 28
    /// Gap between the history note and the button (`gap: 8px`).
    static let addMembersFooterGap: CGFloat = 8
    /// Height of the primary buttons: Add, Add to group, Cancel, Back to group (`height: 52px`).
    static let addMembersButtonHeight: CGFloat = 52
    /// Height of Add more people (`height: 48px`).
    static let addMembersSecondaryButtonHeight: CGFloat = 48
    /// Corner radius of those buttons (`border-radius: 18px`).
    static let addMembersButtonCornerRadius: CGFloat = 18
    /// The primary button's text (`font-size: 16px`).
    static let addMembersButtonTextSize: CGFloat = 16
    /// The confirmation sheet's top padding (`padding: 24px 20px 32px`).
    static let addMembersSheetTopPadding: CGFloat = 24
    /// The confirmation sheet's bottom padding.
    static let addMembersSheetBottomPadding: CGFloat = 32
    /// The confirmation sheet's top corners (`border-radius: 28px 28px 0 0`).
    static let addMembersSheetCornerRadius: CGFloat = 28
    /// Gap between the sheet's title, text and buttons (`gap: 14px`).
    static let addMembersSheetGap: CGFloat = 14
    /// The sheet's title (`font-size: 22px`).
    static let addMembersSheetTitleSize: CGFloat = 22
    /// The done state's top padding (`padding: 56px 20px 28px`).
    static let addMembersDoneTopPadding: CGFloat = 56
    /// Gap between the done state's blocks (`gap: 16px`).
    static let addMembersDoneGap: CGFloat = 16
    /// Gap inside the done state's centred block (`gap: 14px`).
    static let addMembersDoneInnerGap: CGFloat = 14
    /// Side of the done state's tick tile (`64px`).
    static let addMembersDoneIconSize: CGFloat = 64
    /// Corner radius of the tick tile (`border-radius: 22px`).
    static let addMembersDoneIconCornerRadius: CGFloat = 22
    /// Side of the tile's tick (`30px`).
    static let addMembersDoneCheckSize: CGFloat = 30
    /// The done state's title (`font-size: 26px`).
    static let addMembersDoneTitleSize: CGFloat = 26
    /// The widest the done state's line grows (`max-width: 280px`).
    static let addMembersDoneTextMaxWidth: CGFloat = 280
}
