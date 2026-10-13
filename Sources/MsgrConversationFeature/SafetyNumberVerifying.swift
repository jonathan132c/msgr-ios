import Foundation
import MsgrCore
import MsgrStorage

/// What the conversation and Verify screens ask of safety numbers (MSGR-2.7-IOS). The app shell fills it with
/// `LiveSafetyNumbers` over MsgrStorage's `SafetyNumberStore`, which knows this device's aci; the screens only ever
/// name a conversation id, so no aci, key or LibSignalClient type reaches this module.
public protocol SafetyNumberVerifying: Sendable {
    /// The conversation's 60-digit safety number, its scannable bytes (the QR payload) and the verified flag. Throws
    /// `MsgrStorageError.remoteIdentityMissing` while no key has been seen for the peer.
    func safetyNumber(conversationID: String) async throws -> SafetyNumber
    /// Compares the peer's scanned fingerprint bytes with ours. Never writes the verified flag.
    func compare(scanned: Data, conversationID: String) async throws -> SafetyNumberComparison
    /// The "Mark as verified" toggle.
    func setVerified(_ verified: Bool, conversationID: String) async throws
    /// "Accept new safety number": sending is allowed again; the contact stays unverified.
    func acceptSafetyNumberChange(conversationID: String) async throws
}

/// Safety numbers that are never available: previews and a shell without a registered device. The Verify screen shows
/// its unavailable state; nothing is written.
public struct NoopSafetyNumbers: SafetyNumberVerifying {
    public init() {}

    public func safetyNumber(conversationID _: String) async throws -> SafetyNumber {
        throw MsgrStorageError.remoteIdentityMissing
    }

    public func compare(scanned _: Data, conversationID _: String) async throws -> SafetyNumberComparison {
        .mismatch
    }

    public func setVerified(_: Bool, conversationID _: String) async throws {}

    public func acceptSafetyNumberChange(conversationID _: String) async throws {}
}

#if DEBUG
    /// DEBUG builds only: a pinned safety number for previews and the `-msgr-ui-test-chats conversation` launch (which
    /// has no registered identity and must never compute one). `compare` is plain byte equality with `scannable`;
    /// the verified flag lives in memory. Compiled out of Release.
    public actor FixtureSafetyNumbers: SafetyNumberVerifying {
        /// Upstream libsignal's published version-2 test vector digits (docs/safety-numbers.md).
        public static let digits = "300354477692869396892869876765458257569162576843440918079131"
        /// Stand-in scannable bytes: the version-2 protobuf shape with fixed fingerprints.
        public static let scannable = Data([0x08, 0x02, 0x12, 0x22, 0x0A, 0x20] + Array(repeating: 0x12, count: 32)
            + [0x1A, 0x22, 0x0A, 0x20] + Array(repeating: 0xBA, count: 32))

        private var verified: Bool

        public init(verified: Bool = false) {
            self.verified = verified
        }

        public func safetyNumber(conversationID _: String) async throws -> SafetyNumber {
            guard let digits = SafetyNumberDigits(Self.digits) else { throw MsgrStorageError.corruptRecord }
            return SafetyNumber(digits: digits, scannable: Self.scannable, isVerified: verified)
        }

        public func compare(scanned: Data, conversationID _: String) async throws -> SafetyNumberComparison {
            scanned == Self.scannable ? .match : .mismatch
        }

        public func setVerified(_ verified: Bool, conversationID _: String) async throws {
            self.verified = verified
        }

        public func acceptSafetyNumberChange(conversationID _: String) async throws {}
    }
#endif
