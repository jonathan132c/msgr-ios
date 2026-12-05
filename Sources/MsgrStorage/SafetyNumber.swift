import Foundation
import GRDB
import LibSignalClient
import MsgrCore
import MsgrSecurity

/// A conversation's safety number as the Verify screen shows it (MSGR-2.7-IOS): the 60 digits, the scannable
/// fingerprint bytes its QR code carries, and whether the contact is verified. Carries no aci and no key, and no
/// LibSignalClient type, so a feature target can hold one without linking LibSignalClient.
public struct SafetyNumber: Equatable, Sendable {
    public let digits: SafetyNumberDigits
    /// LibSignalClient's `ScannableFingerprint.encoding` (a version-2 protobuf of both sides' fingerprints).
    public let scannable: Data
    /// `MsgrSignalProtocolStore.contactTrust(forName:) == .verified`.
    public let isVerified: Bool

    public init(digits: SafetyNumberDigits, scannable: Data, isVerified: Bool) {
        self.digits = digits
        self.scannable = scannable
        self.isVerified = isVerified
    }
}

/// What comparing a scanned fingerprint against our own found.
public enum SafetyNumberComparison: Equatable, Sendable {
    /// Both sides computed the same safety number: no one sits between them.
    case match
    /// The scanned code is for another pair of keys, another version, or not a fingerprint at all.
    case mismatch
}

/// The fingerprint computation, pinned: LibSignalClient's `NumericFingerprintGenerator` (iterated SHA-512 over each
/// side's identity key and stable identifier) with `iterations` and `version`, and each side's stable identifier is
/// the 16 raw bytes of its aci UUID. docs/safety-numbers.md pins these for the Android client (MSGR-2.6-ANDROID):
/// changing any of them changes every safety number.
public enum SafetyNumberGenerator {
    public static let iterations = 5200
    public static let version = 2

    /// The safety number between `localAci` / `localKey` and `remoteAci` / `remoteKey`: the digits are the same
    /// whichever side computes them; the scannable bytes are each side's mirror image. An aci that is not a UUID
    /// throws `.invalidAci`; LibSignalClient refusing to compute throws `.corruptRecord`.
    static func compute(
        localAci: String,
        localKey: IdentityKey,
        remoteAci: String,
        remoteKey: IdentityKey
    ) throws(MsgrStorageError) -> (digits: SafetyNumberDigits, scannable: ScannableFingerprint) {
        try compute(
            localIdentifier: identifier(localAci),
            localKey: localKey,
            remoteIdentifier: identifier(remoteAci),
            remoteKey: remoteKey
        )
    }

    /// `compute` over raw stable identifiers (internal: the upstream test vector uses phone-number identifiers).
    static func compute(
        localIdentifier: Data,
        localKey: IdentityKey,
        remoteIdentifier: Data,
        remoteKey: IdentityKey
    ) throws(MsgrStorageError) -> (digits: SafetyNumberDigits, scannable: ScannableFingerprint) {
        let fingerprint: Fingerprint
        do {
            fingerprint = try NumericFingerprintGenerator(iterations: iterations).create(
                version: version,
                localIdentifier: localIdentifier,
                localKey: localKey.publicKey,
                remoteIdentifier: remoteIdentifier,
                remoteKey: remoteKey.publicKey
            )
        } catch {
            throw .corruptRecord
        }
        guard let digits = SafetyNumberDigits(fingerprint.displayable.formatted) else { throw .corruptRecord }
        return (digits, fingerprint.scannable)
    }

    /// The 16 raw bytes of `aci`'s UUID (case-insensitive).
    static func identifier(_ aci: String) throws(MsgrStorageError) -> Data {
        guard let uuid = UUID(uuidString: aci) else { throw .invalidAci }
        return withUnsafeBytes(of: uuid.uuid) { Data($0) }
    }
}

/// The Verify screen's storage (MSGR-2.7-IOS): computes a conversation's safety number from the stored identity keys,
/// compares a scanned one, and writes the contact's verified flag. LibSignalClient stays behind this API.
///
/// Invariants:
/// - The remote key is the conversation peer's lowest-device-id `identity_keys` row (identity is per account); none
///   stored is `.remoteIdentityMissing`. The local key is the Keychain identity (`MsgrSignalProtocolStore`). The row
///   is chosen by `MsgrSignalProtocolStore.displayedIdentityKeySQL`, the same query `setVerified` writes against.
/// - `compare` NEVER writes: a match only tells the user; marking verified is the separate `setVerified`, which
///   verifies only the device rows holding the displayed key; a device with another or a changed key keeps the
///   contact unverified (or blocked) until that key is accepted or compared.
/// - Errors are payload-free `MsgrStorageError`s; nothing here logs.
public final class SafetyNumberStore: Sendable {
    private let database: MsgrDatabase
    private let store: MsgrSignalProtocolStore

    public init(database: MsgrDatabase, keychain: any KeychainStoring) {
        self.database = database
        store = MsgrSignalProtocolStore(database: database, keychain: keychain)
    }

    /// The safety number between this device's account (`localAci`) and `conversationID`'s peer.
    public func safetyNumber(conversationID: String, localAci: String) throws(MsgrStorageError) -> SafetyNumber {
        let (remoteAci, computed) = try fingerprint(conversationID: conversationID, localAci: localAci)
        let trust = try storage { try store.contactTrust(forName: remoteAci) }
        return SafetyNumber(
            digits: computed.digits,
            scannable: computed.scannable.encoding,
            isVerified: trust == .verified
        )
    }

    /// Compares `scanned` (the peer's scannable fingerprint, from their QR code) with ours. Not a fingerprint, another
    /// version, or another pair of keys are all `.mismatch`. Writes nothing.
    public func compare(
        scanned: Data,
        conversationID: String,
        localAci: String
    ) throws(MsgrStorageError) -> SafetyNumberComparison {
        let ours = try fingerprint(conversationID: conversationID, localAci: localAci).1.scannable
        return Self.matches(ours, scanned) ? .match : .mismatch
    }

    /// The first of `conversationIDs` (in order) whose safety number `scanned` is, or nil (MSGR-11.218-IOS: the
    /// camera's scan of a code that names no conversation). The Keychain identity is read ONCE for the whole list, not
    /// per conversation; a conversation whose peer has no stored key, or whose fingerprint cannot be computed, is not
    /// a match. Throws only when the local identity cannot be read. Writes nothing.
    public func firstMatch(
        scanned: Data,
        conversationIDs: [String],
        localAci: String
    ) throws(MsgrStorageError) -> String? {
        let localKey = try localIdentityKey()
        for conversationID in conversationIDs {
            guard let (remoteAci, remoteKey) = try? remoteIdentity(conversationID: conversationID),
                  let computed = try? SafetyNumberGenerator.compute(
                      localAci: localAci, localKey: localKey, remoteAci: remoteAci, remoteKey: remoteKey
                  )
            else { continue }
            if Self.matches(computed.scannable, scanned) {
                return conversationID
            }
        }
        return nil
    }

    /// Whether `scanned` is `ours`' other side. A false AND a thrown parse / version error are both a mismatch: either
    /// way it is not our safety number.
    private static func matches(_ ours: ScannableFingerprint, _ scanned: Data) -> Bool {
        (try? ours.compare(againstEncoding: scanned)) ?? false
    }

    /// The "Mark as verified" toggle for `conversationID`'s peer (`MsgrSignalProtocolStore.setVerified`).
    public func setVerified(_ verified: Bool, conversationID: String) throws(MsgrStorageError) {
        let aci = try recipientAci(conversationID: conversationID)
        try storage(.writeFailed) { try store.setVerified(verified, forName: aci) }
    }

    /// "Accept new safety number" for `conversationID`'s peer (`MsgrSignalProtocolStore.acceptIdentityChange`): sending
    /// is allowed again; the contact is NOT verified.
    public func acceptIdentityChange(conversationID: String) throws(MsgrStorageError) {
        let aci = try recipientAci(conversationID: conversationID)
        try storage(.writeFailed) { try store.acceptIdentityChange(forName: aci) }
    }

    /// The peer's aci and the fingerprint between our Keychain identity and the peer's stored key.
    private func fingerprint(
        conversationID: String,
        localAci: String
    ) throws(MsgrStorageError) -> (String, (digits: SafetyNumberDigits, scannable: ScannableFingerprint)) {
        let (remoteAci, remoteKey) = try remoteIdentity(conversationID: conversationID)
        let computed = try SafetyNumberGenerator.compute(
            localAci: localAci,
            localKey: localIdentityKey(),
            remoteAci: remoteAci,
            remoteKey: remoteKey
        )
        return (remoteAci, computed)
    }

    private func recipientAci(conversationID: String) throws(MsgrStorageError) -> String {
        try MessageStore(database: database).recipientAci(conversationID: conversationID)
    }

    private func remoteIdentity(conversationID: String) throws(MsgrStorageError) -> (String, IdentityKey) {
        let aci = try recipientAci(conversationID: conversationID)
        let bytes: Data? = try storage {
            try database.queue.read { db in
                try Data.fetchOne(
                    db,
                    sql: MsgrSignalProtocolStore.displayedIdentityKeySQL,
                    arguments: [aci]
                )
            }
        }
        guard let bytes else { throw .remoteIdentityMissing }
        guard let key = try? IdentityKey(bytes: bytes) else { throw .corruptRecord }
        return (aci, key)
    }

    private func localIdentityKey() throws(MsgrStorageError) -> IdentityKey {
        try storage { try store.identityKeyPair(context: NullContext()).identityKey }
    }

    /// Runs `body`, passing a `MsgrStorageError` through and mapping anything else to `fallback`.
    private func storage<T>(
        _ fallback: MsgrStorageError = .readFailed,
        _ body: () throws -> T
    ) throws(MsgrStorageError) -> T {
        do {
            return try body()
        } catch let error as MsgrStorageError {
            throw error
        } catch {
            throw fallback
        }
    }
}
