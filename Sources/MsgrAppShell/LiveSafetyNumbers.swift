import Foundation
import MsgrAPI
import MsgrConversationFeature
import MsgrSecurity
import MsgrStorage

/// The conversation screens' safety numbers over the real store (MSGR-2.7-IOS): MsgrStorage's `SafetyNumberStore` on
/// the shared encrypted database and Keychain, with this device's aci from its credential — the aci stays here in the
/// shell and never reaches MsgrConversationFeature.
///
/// Built lazily, on the first call, so opening a screen never opens the database by itself; a failure to open is thrown
/// to the caller and retried on the next call. An actor, so the store is built once. Nothing here logs.
actor LiveSafetyNumbers: SafetyNumberVerifying {
    private let database: LaunchDatabase
    private let keychain: any KeychainStoring
    private let credential: DeviceCredential
    private var store: SafetyNumberStore?

    init(database: LaunchDatabase, keychain: any KeychainStoring, credential: DeviceCredential) {
        self.database = database
        self.keychain = keychain
        self.credential = credential
    }

    func safetyNumber(conversationID: String) async throws -> SafetyNumber {
        try resolve().safetyNumber(conversationID: conversationID, localAci: credential.aci)
    }

    func compare(scanned: Data, conversationID: String) async throws -> SafetyNumberComparison {
        try resolve().compare(scanned: scanned, conversationID: conversationID, localAci: credential.aci)
    }

    func setVerified(_ verified: Bool, conversationID: String) async throws {
        try resolve().setVerified(verified, conversationID: conversationID)
    }

    func acceptSafetyNumberChange(conversationID: String) async throws {
        try resolve().acceptIdentityChange(conversationID: conversationID)
    }

    private func resolve() throws(MsgrStorageError) -> SafetyNumberStore {
        if let store {
            return store
        }
        let built = try SafetyNumberStore(database: database.database(), keychain: keychain)
        store = built
        return built
    }
}
