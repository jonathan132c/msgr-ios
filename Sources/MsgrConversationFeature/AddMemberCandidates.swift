import Foundation

/// One person Add members can offer (MSGR-6.5-IOS). `id` is an opaque handle the shell resolves to an aci — never the
/// aci itself — and the SAME person carries the same `id` in Recent chats and Contacts, so one selection covers both.
public struct AddMemberCandidate: Equatable, Sendable, Identifiable {
    public let id: String
    /// The name this device knows ("Unknown" when none), never a number or an aci.
    public let name: String
    /// The locally known username, as text only, for in-memory search; nil when none is known.
    public let username: String?
    /// When this account last messaged them (ms-epoch), for Recent chats' "Messaged today" line; nil for a contact.
    public let lastMessagedAt: Int64?
    /// Already in the group: listed checked and disabled with "Already in this group".
    public let isMember: Bool
    /// MSGR-33.7-IOS: the person's published "allows screenshots" flag (their stored peer profile); the row's avatar
    /// and the selected chip draw the warning dot from it.
    public let screenshotsAllowed: Bool

    public init(
        id: String,
        name: String,
        username: String? = nil,
        lastMessagedAt: Int64? = nil,
        isMember: Bool = false,
        screenshotsAllowed: Bool = false
    ) {
        self.screenshotsAllowed = screenshotsAllowed
        self.id = id
        self.name = name
        self.username = username
        self.lastMessagedAt = lastMessagedAt
        self.isMember = isMember
    }
}

/// What the Contacts tab can show: the matched contacts, or why it shows Find contacts instead.
public enum AddMemberContacts: Equatable, Sendable {
    /// Contacts matched by local discovery (MSGR-2.9-IOS), possibly none.
    case matched([AddMemberCandidate])
    /// Contacts access not asked yet: Find contacts' Continue runs the in-context prompt.
    case notDetermined
    /// Denied or restricted: only the Settings app can change it.
    case denied
    /// Limited access that matched nobody: Settings can share more contacts.
    case limitedNoMatches
    /// Access is granted and the lookup is running (names are joined to the matches only by a lookup).
    case searching
    /// The lookup failed (offline, the server failed): Try again.
    case unavailable
    /// The server's daily lookup budget is spent (a 429): no Try again, since it cannot succeed until later.
    case rateLimited
}

/// Both lists Add members draws, read once when the screen opens.
public struct AddMemberCandidates: Equatable, Sendable {
    /// People of accepted, unblocked 1:1 chats, newest first (no blocked person, no Note to Self).
    public var recents: [AddMemberCandidate]
    public var contacts: AddMemberContacts

    public init(recents: [AddMemberCandidate], contacts: AddMemberContacts) {
        self.recents = recents
        self.contacts = contacts
    }
}
