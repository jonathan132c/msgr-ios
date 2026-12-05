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
    ///
    /// MSGR-11.218-IOS: the candidates are one narrow read (`ConversationStore.safetyScanCandidates`, ids and titles
    /// only, `scanLimit + 1` rows to tell "more than the limit") instead of the whole chat-list snapshot, and the
    /// Keychain identity is read once per scan (`SafetyNumberStore.firstMatch`), not once per conversation. The
    /// results are unchanged: an unreadable identity matches nothing (`.noMatch`, or `.unavailable` past `scanLimit`),
    /// as when each per-conversation compare failed, and no candidates read no identity at all.
    func match(scanned: Data) async -> CameraSafetyNumberResult {
        guard let store = try? resolve(),
              let opened = try? database.database(),
              let candidates = try? ConversationStore(database: opened).safetyScanCandidates(limit: Self.scanLimit + 1)
        else { return .unavailable }
        let compared = Array(candidates.prefix(Self.scanLimit))
        let matched = compared.isEmpty ? nil : try? store.firstMatch(
            scanned: scanned, conversationIDs: compared.map(\.id), localAci: credential.aci
        )
        if let matched, let candidate = compared.first(where: { $0.id == matched }) {
            return .match(name: candidate.title ?? ConversationPresenter.unknownName)
        }
        return candidates.count > Self.scanLimit ? .unavailable : .noMatch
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
