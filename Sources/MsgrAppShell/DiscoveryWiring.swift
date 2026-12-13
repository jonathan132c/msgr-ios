import Foundation
import MsgrAPI
import MsgrChatsFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage

/// Find contacts' live seam (MSGR-2.9-IOS): the address book (`ContactNumberSource`), each number normalised to E.164
/// with the device region's calling code (`E164(addressBook:defaultCallingCode:)`; a number that does not normalise is
/// skipped, never guessed), MsgrAPI's `DiscoveryManager` (only HMAC hashes leave), and the matches stored as hashes
/// and acis in `DiscoveredContactStore`. Contact names are joined back to the matches in memory, for the picker; none
/// is uploaded. Only the contact the user then CHOOSES has its name remembered, locally in the encrypted database, as
/// the conversation's last fallback name (MSGR-2.12-IOS). A contact with no name shows as "Contact on msgr", never as
/// its number, and carries no `contactName`, so that placeholder is never stored as a name.
struct LiveContactDiscovery: ContactDiscovering {
    /// The picker's label for a match the address book has no name for (never stored as a name).
    static let unnamedContact = "Contact on msgr"

    let source: any ContactNumberSource
    let manager: DiscoveryManager
    let database: @Sendable () throws -> MsgrDatabase
    let keychain: any KeychainStoring
    let region: CallingCode
    let now: @Sendable () -> Date

    func verifiedContactACIs() async throws -> AsyncThrowingStream<Set<String>, any Error> {
        try MsgrSignalProtocolStore(database: database(), keychain: keychain).verifiedContactACIs()
    }

    func verifiedContactACIs(in candidates: Set<String>) async throws -> AsyncThrowingStream<Set<String>, any Error> {
        try MsgrSignalProtocolStore(database: database(), keychain: keychain).verifiedContactACIs(in: candidates)
    }

    func access() async -> ContactsAccess {
        source.access()
    }

    func requestAccess() async -> ContactsAccess {
        guard source.access() == .notDetermined else { return source.access() }
        return await source.requestAccess()
    }

    func discover() async throws(ContactDiscoveryFailure) -> [DiscoveredContact] {
        let access = source.access()
        guard access == .authorized || access == .limited else { return [] }
        let contacts: [AddressBookContact]
        do {
            contacts = try source.contacts()
        } catch {
            throw .failed
        }
        var names: [E164: String] = [:]
        for contact in contacts {
            for raw in contact.numbers {
                guard let number = E164(addressBook: raw, defaultCallingCode: region), names[number] == nil else {
                    continue
                }
                names[number] = contact.displayName
            }
        }
        let outcome: DiscoveryOutcome
        do throws(DiscoveryFailure) {
            outcome = try await manager.discover(Array(names.keys))
        } catch .rateLimited {
            throw .rateLimited
        } catch {
            throw .failed
        }
        let matches = outcome.matches.map { DiscoveredMatch(numberHash: $0.numberHash, aci: $0.aci) }
        try? DiscoveredContactStore(database: database())
            .replaceMatches(matches, now: Int64((now().timeIntervalSince1970 * 1000).rounded()))
        // MSGR-33.7-IOS: each match's stored screenshot flag, for the picker's warning dot; unreadable = no dot.
        let flagged = (try? PeerProfileStore(database: database()).screenshotsAllowedAcis(
            outcome.matches.map(\.aci)
        )) ?? []
        var seen = Set<String>()
        return outcome.matches.compactMap { match in
            guard seen.insert(match.aci).inserted else { return nil }
            let name = names[match.number]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return DiscoveredContact(
                aci: match.aci,
                displayName: name.isEmpty ? Self.unnamedContact : name,
                contactName: name.isEmpty ? nil : name,
                allowsScreenshots: flagged.contains(match.aci.lowercased())
            )
        }
    }

    /// The calling code national numbers are read with: the device region's, else +1.
    static func deviceRegion(_ locale: Locale = .current) -> CallingCode {
        locale.region.flatMap { CallingCode.forRegion($0.identifier) } ?? .unitedStates
    }
}

extension AppEnvironment {
    /// Find contacts for `credential`, or nil where there is no address book (the macOS package build). Building it
    /// never asks for Contacts access. A DEBUG UI-test launch gets the scripted one (`-msgr-ui-test-contacts`) or none.
    func makeContactDiscovery(credential: DeviceCredential) -> (any ContactDiscovering)? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return UITestLaunchMode.contactDiscovery()
            }
        #endif
        #if canImport(Contacts) && os(iOS)
            let launchDatabase = database
            return LiveContactDiscovery(
                source: LiveContactsNumberSource(),
                manager: DiscoveryManager(client: MsgrClient(baseURL: baseURL, credential: credential)),
                database: { try launchDatabase.database() },
                keychain: keychain,
                region: LiveContactDiscovery.deviceRegion(),
                now: { Date() }
            )
        #else
            return nil
        #endif
    }
}
