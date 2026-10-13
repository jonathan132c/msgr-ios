import MsgrCore

/// Looks a username up for the New message sheet (MSGR-4.9-IOS). The app shell fills it with MsgrAPI's
/// `UsernameManager` (which sends only the SHA-256 of the name); this module does not link MsgrAPI, so the lookup is
/// the only way the Chats tab reaches the network, and chat search still never can.
public protocol UsernameResolving: Sendable {
    /// The account `username` points at.
    func aci(for username: Username) async -> UsernameResolution
}

/// What a username lookup found.
public enum UsernameResolution: Equatable, Sendable {
    /// The username belongs to the account `aci`.
    case found(aci: String)
    /// Nobody has that username (404).
    case notFound
    /// The lookup did not complete (offline, server error).
    case failed
}

/// What the New message sheet's Find did.
public enum UsernameLookupOutcome: Equatable, Sendable {
    /// The direct conversation with the username's account is open (created when needed); its id.
    case opened(conversationID: String)
    /// Nobody has that username, or what was typed cannot be a username.
    case notFound
    /// The lookup or the conversation could not be completed.
    case failed

    /// What the sheet says beneath the field; nil when a conversation opened. Static: never echoes the name.
    public var message: String? {
        switch self {
        case .opened: nil
        case .notFound: "No one has that username"
        case .failed: "Could not look that up. Try again."
        }
    }
}
