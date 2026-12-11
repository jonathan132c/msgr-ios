import SwiftUI

/// The regular-width Settings split (MSGR-32.7-IOS, design/msgr/iPadSettings.dc.html, 1180 × 820): a 380 pt list column
/// on `--surface-2` (the existing `MsgrColor.sidebarFill`) beside a detail column. Every value below is that artboard's
/// inline style; roles live in the shell's `SettingsSplitStyle`. No new colour: the artboard's `--raised`, `--surface`,
/// `--accent-fade`, `--on-accent`, `--on-accent-muted`, `--text`, `--muted` and `--bg` all exist already.
public extension MsgrMetric {
    /// The list column's width (`nav` `width: 380px`).
    static let settingsSplitListWidth: CGFloat = 380
    /// The list column's trailing border (`border-right: 1px solid var(--raised)`).
    static let settingsSplitBorderWidth: CGFloat = 1
    /// The top bar holding "< Chats" (`height: 56px; padding: 0 16px 0 8px`).
    static let settingsSplitTopBarHeight: CGFloat = 56
    static let settingsSplitTopBarLeading: CGFloat = 8
    static let settingsSplitTopBarTrailing: CGFloat = 16
    /// The "< Chats" link (`height: 44px; padding: 0 12px 0 6px; border-radius: 14px; gap: 2px`, a 22 pt chevron).
    static let settingsSplitBackHeight: CGFloat = 44
    static let settingsSplitBackPaddingLeading: CGFloat = 6
    static let settingsSplitBackPaddingTrailing: CGFloat = 12
    static let settingsSplitBackRadius: CGFloat = 14
    static let settingsSplitBackIconSize: CGFloat = 22
    static let settingsSplitBackGap: CGFloat = 2
    /// The list pane (`gap: 16px; padding: 0 16px 20px 16px`).
    static let settingsSplitPaneGap: CGFloat = 16
    static let settingsSplitPanePaddingHorizontal: CGFloat = 16
    static let settingsSplitPanePaddingBottom: CGFloat = 20
    /// The "Settings" title (`font-size: 30px; letter-spacing: -0.5px; margin: 0 4px`).
    static let settingsSplitTitleSize: CGFloat = 30
    static let settingsSplitTitleTracking: CGFloat = -0.5
    static let settingsSplitTitleInset: CGFloat = 4
    /// The profile row (`min-height: 76px; padding: 0 14px; border-radius: 18px; gap: 14px`).
    static let settingsSplitProfileRowMinHeight: CGFloat = 76
    static let settingsSplitProfileRowPadding: CGFloat = 14
    static let settingsSplitProfileRowRadius: CGFloat = 18
    static let settingsSplitProfileAvatarSize: CGFloat = 52
    static let settingsSplitProfileAvatarRadius: CGFloat = 18
    static let settingsSplitProfileSpacing: CGFloat = 14
    static let settingsSplitProfileTextSpacing: CGFloat = 2
    static let settingsSplitProfileTitleSize: CGFloat = 17
    static let settingsSplitProfileInitialSize: CGFloat = 20
    static let settingsSplitProfileChevronSize: CGFloat = 18
    /// A group card (`border-radius: 18px; padding: 4px`).
    static let settingsSplitGroupRadius: CGFloat = 18
    static let settingsSplitGroupPadding: CGFloat = 4
    /// A row (`height: 44px; padding: 0 10px; border-radius: 14px; gap: 12px`, meta `font-size: 13px`).
    static let settingsSplitRowHeight: CGFloat = 44
    static let settingsSplitRowPadding: CGFloat = 10
    static let settingsSplitRowRadius: CGFloat = 14
    static let settingsSplitRowSpacing: CGFloat = 12
    static let settingsSplitMetaSize: CGFloat = 13
    /// The detail pane (`gap: 10px; padding: 12px 56px 20px 56px`).
    static let settingsSplitDetailPaddingTop: CGFloat = 12
    static let settingsSplitDetailPaddingHorizontal: CGFloat = 56
    static let settingsSplitDetailPaddingBottom: CGFloat = 20
    static let settingsSplitDetailGap: CGFloat = 10
    /// A page title (`h2`: `font-size: 28px; letter-spacing: -0.4px; margin: 12px 4px 14px 4px`).
    static let settingsSplitPageTitleSize: CGFloat = 28
    static let settingsSplitPageTitleTracking: CGFloat = -0.4
    static let settingsSplitPageTitleTop: CGFloat = 12
    static let settingsSplitPageTitleHorizontal: CGFloat = 4
    static let settingsSplitPageTitleBottom: CGFloat = 14
}
