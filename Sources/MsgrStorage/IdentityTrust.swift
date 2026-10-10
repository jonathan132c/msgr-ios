/// The trust state of a remote identity key: the `identity_keys.trust` column.
///
/// Invariant: a key that replaced an earlier one for the same address is `changedUnverified` until the user re-trusts
/// it (`MsgrSignalProtocolStore.markIdentityTrusted(for:)`); while it is, sending to that address is refused. This is
/// the value a later screen reads to show a safety-number change.
public enum IdentityTrust: Int, Sendable {
    /// The first key ever seen for the address (trust on first use).
    case trustedOnFirstUse = 0
    /// The user compared safety numbers or re-trusted the key explicitly.
    case verified = 1
    /// The key replaced a different one and the user has not re-trusted it yet.
    case changedUnverified = 2
}
