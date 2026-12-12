import Foundation

/// MSGR-32.15-IOS: whose account authority this device holds, as the Settings screens need to know it.
///
/// `MsgrSettingsFeature` sits below `MsgrAppShell`, so it cannot import the shell's `AccountMode` (MSGR-32.2-IOS); this
/// is its downward-only mirror, mapped in `MsgrAppShell/AccountMode+Settings.swift`. It is never derived from a size
/// class: an iPhone Duo unfolded to regular width is still `.phone`.
public enum SettingsAccountMode: Equatable, Sendable, CaseIterable {
    /// The account's phone: every account-level control is present.
    case phone
    /// A linked device (an iPad): account-level authority stays with the phone.
    case linkedDevice
}
