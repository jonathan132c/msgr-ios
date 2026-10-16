/// The one rule for what a direct conversation is called (MSGR-2.9-IOS): a decrypted, nonblank profile name, else the
/// validated username this device used to start the conversation, else nil — which every screen renders as "Unknown".
///
/// Invariants: the result is only ever one of those two trusted local facts. It is never an aci, never a phone number,
/// and never a guess: with neither fact known it is nil. MsgrStorage's title SQL (`PeerProfileStore`) implements the
/// same rule in SQL (`COALESCE(NULLIF(TRIM(name), ''), username)`); `DisplayNameRuleTests` and the storage tests pin
/// that both agree.
public enum DisplayNameRule {
    /// The display name for a peer, or nil when nothing trusted is known.
    public static func resolve(profileName: String?, username: String?) -> String? {
        if let name = profileName.flatMap(ProfileName.init) {
            return name.value
        }
        if let username = username.flatMap(Username.init) {
            return username.value
        }
        return nil
    }
}
