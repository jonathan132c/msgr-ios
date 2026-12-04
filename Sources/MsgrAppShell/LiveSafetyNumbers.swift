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
actor LiveSafetyNumbers: SafetyNumberVerifying, SafetyNumberScanning {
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

    /// MSGR-31.12-IOS: a safety number code the camera scanned names no conversation, so it is compared with each
    /// accepted (listed), unblocked direct conversation's safety number — at most `scanLimit` of them, on this actor,
    /// never the main one — and the first match names its contact. A compare never writes; a peer with no key yet is
    /// not a match. An unreadable store, or more conversations than `scanLimit` with no match among those compared, is
    /// `.unavailable` — the comparison did not run against everyone, so it never reads as a mismatch.
    func match(scanned: Data) async -> CameraSafetyNumberResult {
        guard let store = try? resolve(),
              let entries = try? ConversationStore(database: database.database()).snapshot(ChatListQuery()).entries
        else { return .unavailable }
        let direct = entries.filter { $0.kind == .direct && !$0.isBlocked }
        for entry in direct.prefix(Self.scanLimit) {
            let compared = try? store.compare(scanned: scanned, conversationID: entry.id, localAci: credential.aci)
            if compared == .match {
                return .match(name: entry.title ?? ConversationPresenter.unknownName)
            }
        }
        return direct.count > Self.scanLimit ? .unavailable : .noMatch
    }

    /// The most conversations one camera scan compares against (each compare is a 5200-iteration fingerprint).
    static let scanLimit = 200

    private func resolve() throws(MsgrStorageError) -> SafetyNumberStore {
        if let store {
            return store
        }
        let built = try SafetyNumberStore(database: database.database(), keychain: keychain)
        store = built
        return built
    }
}
