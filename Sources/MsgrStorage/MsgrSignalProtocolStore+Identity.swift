import Foundation
import LibSignalClient
import MsgrSecurity

/// Keychain-backed identity reads for the IdentityKeyStore conformance.
public extension MsgrSignalProtocolStore {
    func identityKeyPair(context _: StoreContext) throws -> IdentityKeyPair {
        let storedBytes: Data?
        do {
            storedBytes = try keychain.get(.identityKeyPair)
        } catch {
            throw MsgrStorageError.keychainUnavailable
        }
        guard let bytes = storedBytes,
              let pair = try? IdentityKeyPair(bytes: bytes)
        else { throw MsgrStorageError.identityMissing }
        return pair
    }

    func localRegistrationId(context _: StoreContext) throws -> UInt32 {
        guard let bytes = try? keychain.get(.registrationId),
              let text = String(bytes: bytes, encoding: .utf8),
              let registrationId = UInt32(text)
        else { throw MsgrStorageError.identityMissing }
        return registrationId
    }
}
