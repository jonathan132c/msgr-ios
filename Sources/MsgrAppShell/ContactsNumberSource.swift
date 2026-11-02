import Foundation
import MsgrChatsFeature

/// One address-book entry as discovery needs it: the name to show in the picker (in memory; only a contact the user
/// then chooses has it kept, locally, as the conversation's fallback name — MSGR-2.12-IOS) and its phone numbers as
/// the address book spells them.
struct AddressBookContact: Equatable, Sendable {
    let displayName: String
    let numbers: [String]
}

/// Where Find contacts reads the address book. The live one is `ContactsNumberSource` (the Contacts framework);
/// tests and the DEBUG UI-test launch script it.
protocol ContactNumberSource: Sendable {
    func access() -> ContactsAccess
    func requestAccess() async -> ContactsAccess
    /// The readable contacts: under limited access, only the ones the user shared.
    func contacts() throws -> [AddressBookContact]
}

#if canImport(Contacts)
    import Contacts

    /// The address book through `CNContactStore` (MSGR-2.9-IOS). It fetches ONLY the given name, family name,
    /// organization and phone numbers — no addresses, emails, notes or photos — and keeps nothing: the names stay in
    /// memory for the picker and are never uploaded (only a CHOSEN contact's name is later kept in the encrypted
    /// database as its conversation's fallback name, MSGR-2.12-IOS); the numbers are only ever hashed. Under iOS 18's
    /// limited access `CNContactStore` itself returns only the contacts the user shared. Access is requested only by
    /// `requestAccess()`, which Find contacts calls on the user's Continue — never at launch. Nothing here logs.
    struct LiveContactsNumberSource: ContactNumberSource {
        func access() -> ContactsAccess {
            Self.map(CNContactStore.authorizationStatus(for: .contacts))
        }

        func requestAccess() async -> ContactsAccess {
            _ = try? await CNContactStore().requestAccess(for: .contacts)
            return access()
        }

        func contacts() throws -> [AddressBookContact] {
            let keys: [CNKeyDescriptor] = [
                CNContactGivenNameKey as CNKeyDescriptor,
                CNContactFamilyNameKey as CNKeyDescriptor,
                CNContactOrganizationNameKey as CNKeyDescriptor,
                CNContactPhoneNumbersKey as CNKeyDescriptor,
            ]
            var found: [AddressBookContact] = []
            try CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, _ in
                let numbers = contact.phoneNumbers.map(\.value.stringValue)
                guard !numbers.isEmpty else { return }
                let person = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                let name = person.isEmpty ? contact.organizationName : person
                found.append(AddressBookContact(displayName: name, numbers: numbers))
            }
            return found
        }

        private static func map(_ status: CNAuthorizationStatus) -> ContactsAccess {
            switch status {
            case .notDetermined: .notDetermined
            case .restricted: .restricted
            case .denied: .denied
            case .authorized: .authorized
            default:
                // `.limited` exists from iOS 18 / macOS 15; anything newer reads as limited, never as full access.
                .limited
            }
        }
    }
#endif
