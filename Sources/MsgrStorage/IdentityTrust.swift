/// The trust state of a remote identity key: the `identity_keys.trust` column, one row per (aci, device).
///
/// Invariants (MSGR-2.7-IOS):
/// - A key that replaced an earlier one for the same address is `changedUnverified` — the verified flag is cleared —
///   until the user accepts it (`MsgrSignalProtocolStore.acceptIdentityChange(forName:)`, which makes it
///   `trustedOnFirstUse`, NOT verified) or verifies it; while it is, sending to that address is refused.
/// - A contact is verified (the badge, `ConversationSnapshot.isVerified`) only when every one of its device rows is
///   `verified` (`MsgrSignalProtocolStore.contactTrust(forName:)` is the same aggregate).
public enum IdentityTrust: Int, Sendable {
    /// The first key ever seen for the address (trust on first use), or a change the user accepted without verifying.
    case trustedOnFirstUse = 0
    /// The user compared safety numbers (digits or QR) and marked the contact verified.
    case verified = 1
    /// The key replaced a different one and the user has not accepted or verified it yet.
    case changedUnverified = 2
}
