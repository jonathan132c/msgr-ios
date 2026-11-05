#if DEBUG
    import Foundation
    import LibSignalClient
    import MsgrSecurity
    import MsgrStorage

    /// DEBUG builds only (MSGR-18.2-IOS): gives a UI-test peer one stored identity key, trusted on first use, through
    /// the production `saveIdentity`, so the contact profile's Verify safety number round trip runs over the REAL
    /// verified flag (`SafetyNumberStore.setVerified` → `identity_keys.trust` → the conversation snapshot's
    /// `isVerified`). The key is freshly generated and belongs to no one; the throwaway UI-test database is the only
    /// place it is written. Compiled out of Release.
    public enum ContactProfileUITestIdentity {
        /// Stores a fresh identity key for `aci`'s device 1 in `database`, trusted on first use.
        public static func seedPeerIdentity(aci: String, database: MsgrDatabase) throws {
            let store = MsgrSignalProtocolStore(database: database, keychain: InMemoryKeychain())
            let address = try ProtocolAddress(name: aci.lowercased(), deviceId: 1)
            _ = try store.saveIdentity(
                IdentityKeyPair.generate().identityKey,
                for: address,
                context: NullContext()
            )
        }
    }
#endif
