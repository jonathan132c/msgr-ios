/// Who can see this account's phone number (MSGR-4.8-IOS, the Privacy screen's "Who can see my number").
///
/// A local preference in P0: the wire contract has no route for it, and the profile-share decision reads it later. The
/// raw values are what the `preferences` table stores (its CHECK constraint names exactly these three), so a raw value
/// is never renamed.
public enum NumberVisibility: String, CaseIterable, Equatable, Hashable, Sendable {
    case nobody
    case myContacts
    case everyone

    /// The value the Privacy row shows: Nobody / My contacts / Everyone (design/msgr/Privacy.dc.html).
    public var displayName: String {
        switch self {
        case .nobody: "Nobody"
        case .myContacts: "My contacts"
        case .everyone: "Everyone"
        }
    }
}
