/// The Contacts permission, as Find contacts reads it (MSGR-2.9-IOS). The cases are `CNAuthorizationStatus`'s.
public enum ContactsAccess: Equatable, Sendable {
    /// Not asked yet: the system prompt is available (asked only from Find contacts, never at launch).
    case notDetermined
    /// The user refused. iOS will not ask again; only the Settings app can change it.
    case denied
    /// A device policy forbids access; the user may not be able to change it.
    case restricted
    /// iOS 18: access to the contacts the user picked only.
    case limited
    /// Full access.
    case authorized
}

/// One address-book contact who is on msgr: the matched account and the contact's name as THIS device's address book
/// spells it. The name is held in memory for the picker only — it is never stored or uploaded.
public struct DiscoveredContact: Equatable, Hashable, Sendable, Identifiable {
    public let aci: String
    public let displayName: String

    public var id: String {
        aci
    }

    public init(aci: String, displayName: String) {
        self.aci = aci
        self.displayName = displayName
    }
}

/// Why discovery did not complete.
public enum ContactDiscoveryFailure: Error, Equatable, Sendable {
    /// The server is limiting lookups; try again later.
    case rateLimited
    /// Offline or the server failed.
    case failed
}

/// Reads the Contacts permission, asks for it, and finds which permitted contacts are on msgr. The app shell fills it
/// (Contacts framework + MsgrAPI's DiscoveryManager); this module still links no MsgrAPI, so chat search can never
/// reach the network and the Chats tab reaches discovery only through this seam.
public protocol ContactDiscovering: Sendable {
    func access() async -> ContactsAccess
    /// Shows the system prompt (only meaningful while `.notDetermined`); the access afterwards.
    func requestAccess() async -> ContactsAccess
    /// Looks the permitted contacts' numbers up (only hashes leave the device) and returns the matches.
    func discover() async throws(ContactDiscoveryFailure) -> [DiscoveredContact]
}
