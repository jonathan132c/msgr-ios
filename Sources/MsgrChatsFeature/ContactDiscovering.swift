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
/// spells it. The matches are held in memory for the picker; nothing about them is uploaded. Only when the user
/// CHOOSES a contact is its `contactName` remembered — locally, in the encrypted database — as the conversation's last
/// fallback name (MSGR-2.12-IOS: after the profile name and the username), so it never reads "Unknown".
public struct DiscoveredContact: Equatable, Hashable, Sendable, Identifiable {
    public let aci: String
    /// What the picker shows: the contact's name, or a placeholder ("Contact on msgr") when the address book has none.
    public let displayName: String
    /// The contact's nonblank address-book name; nil when it has none. Never the picker's placeholder, so a
    /// placeholder can never become a stored name.
    public let contactName: String?

    public var id: String {
        aci
    }

    public init(aci: String, displayName: String, contactName: String?) {
        self.aci = aci
        self.displayName = displayName
        self.contactName = contactName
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
    func verifiedContactACIs() async throws -> AsyncThrowingStream<Set<String>, any Error>
    func verifiedContactACIs(in candidates: Set<String>) async throws -> AsyncThrowingStream<Set<String>, any Error>
    func access() async -> ContactsAccess
    /// Shows the system prompt (only meaningful while `.notDetermined`); the access afterwards.
    func requestAccess() async -> ContactsAccess
    /// Looks the permitted contacts' numbers up (only hashes leave the device) and returns the matches.
    func discover() async throws(ContactDiscoveryFailure) -> [DiscoveredContact]
    /// MSGR-33.7-IOS: the lowercased acis among `candidates` whose stored "allows screenshots" flag is true, now and
    /// after every committed change to it (local reads only). A thrown or failed stream means unreadable: no dot.
    func screenshotsAllowedACIs(in candidates: Set<String>) async throws -> AsyncThrowingStream<Set<String>, any Error>
}

public extension ContactDiscovering {
    func screenshotsAllowedACIs(in _: Set<String>) async throws -> AsyncThrowingStream<Set<String>, any Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func verifiedContactACIs() async throws -> AsyncThrowingStream<Set<String>, any Error> {
        AsyncThrowingStream { $0.finish() }
    }

    /// Providers with an account-wide observation can serve the picker through the same subscription.
    func verifiedContactACIs(in candidates: Set<String>) async throws -> AsyncThrowingStream<Set<String>, any Error> {
        let updates = try await verifiedContactACIs()
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                do {
                    for try await verified in updates {
                        continuation.yield(verified.intersection(candidates))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
