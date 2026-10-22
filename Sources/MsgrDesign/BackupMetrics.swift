import CoreGraphics

/// The secure-backup setup screen's sizes (design/msgr/Backups.dc.html, MSGR-9.3-IOS). Its colors stay in Tokens.swift
/// with the rest of the palette; these live beside it only to keep that file within the length limit.
public extension MsgrMetric {
    /// Gap between the backup setup screen's blocks (the artboard's column `gap: 14px`).
    static let backupScreenGap: CGFloat = 14
    /// The setup screen's title (`h1`, Bricolage 700, `24px`).
    static let backupTitleSize: CGFloat = 24
    /// Padding inside the recovery-key card (`padding: 16px`).
    static let backupKeyCardPadding: CGFloat = 16
    /// Corner radius of the recovery-key card (`border-radius: 20px`).
    static let backupKeyCardCornerRadius: CGFloat = 20
    /// Gap between the key card's label row and its grid (`gap: 12px`).
    static let backupKeyCardGap: CGFloat = 12
    /// Gap between two rows of the key grid (`gap: 10px 8px`).
    static let backupKeyRowGap: CGFloat = 10
    /// Gap between two columns of the key grid, and between the paired buttons and tier cards (`gap: 8px`).
    static let backupKeyColumnGap: CGFloat = 8
    /// A key group (JetBrains Mono 500, `16px`).
    static let backupKeyGroupSize: CGFloat = 16
    /// Letter spacing of a key group (`letter-spacing: 1px`).
    static let backupKeyGroupTracking: CGFloat = 1
    /// Height of Password manager and Print or write down (`height: 48px`).
    static let backupActionHeight: CGFloat = 48
    /// Corner radius of those buttons (`border-radius: 16px`).
    static let backupActionCornerRadius: CGFloat = 16
    /// Padding inside a tier card (`padding: 14px`).
    static let backupTierPadding: CGFloat = 14
    /// Corner radius of a tier card (`border-radius: 18px`).
    static let backupTierCornerRadius: CGFloat = 18
    /// Border width of a tier card (`border: 2px`).
    static let backupTierBorder: CGFloat = 2
    /// Gap between a tier card's lines (`gap: 4px`).
    static let backupTierGap: CGFloat = 4
    /// A tier card's title (Bricolage 700, `20px`).
    static let backupTierTitleSize: CGFloat = 20
    /// Padding inside the acknowledgment panel (`padding: 14px`).
    static let backupAckPadding: CGFloat = 14
    /// Corner radius of the acknowledgment panel (`border-radius: 16px`).
    static let backupAckCornerRadius: CGFloat = 16
    /// Gap between the acknowledgment's checkbox and its text (`gap: 12px`).
    static let backupAckGap: CGFloat = 12
    /// The acknowledgment's text (`font-size: 14px`).
    static let backupAckTextSize: CGFloat = 14
    /// Side of the acknowledgment's checkbox (`22px`).
    static let backupCheckboxSize: CGFloat = 22
    /// Height of Turn on backups (`height: 52px`).
    static let backupPrimaryHeight: CGFloat = 52
    /// Corner radius of Turn on backups (`border-radius: 18px`).
    static let backupPrimaryCornerRadius: CGFloat = 18
    /// Turn on backups' label (`font-size: 16px`).
    static let backupPrimaryTextSize: CGFloat = 16
    /// Gap between Turn on backups and its footnote (`gap: 8px`).
    static let backupFooterGap: CGFloat = 8
}
