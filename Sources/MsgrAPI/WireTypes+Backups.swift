import Foundation

/// The server-confirmed backup provider. Unknown spellings and null are refused by Codable.
public enum BackupServiceTier: String, Codable, Equatable, Sendable {
    case free
    case paid
}

/// `PUT /backups/tier`: an absent receipt is omitted, never serialized as null.
public struct SetBackupTierRequest: Codable, Equatable, Sendable {
    public let tier: BackupServiceTier
    public let receipt: String?

    public init(tier: BackupServiceTier, receipt: String? = nil) {
        self.tier = tier
        self.receipt = receipt
    }
}

/// The granted tier, which may differ from the requested one.
public struct BackupTierResponse: Codable, Equatable, Sendable {
    public let tier: BackupServiceTier
}

/// `POST /backups/media/upload-url`: stable attachment id and exact nonce-prefixed sealed length.
public struct BackupMediaUploadURLRequest: Codable, Equatable, Sendable {
    public let mediaId: String
    public let contentLength: Int64

    public init(mediaId: String, contentLength: Int64) {
        self.mediaId = mediaId
        self.contentLength = contentLength
    }
}

// The secure-backup bodies and headers of MSGR-9.1-SERVER (MSGR-9.3-IOS; docs/secure-backups.md). Field names are the
// wire names verbatim; binary values are standard base64 `Data` through `MsgrWire`'s coders.

/// `PUT /backups/auth` request: the 33-byte serialized auth public key (`0x05 || X25519`) the backup's signed requests
/// are verified with. The server refuses anything that is not standard base64 of 33 bytes starting 0x05 (400).
public struct SetBackupAuthRequest: Codable, Equatable, Sendable {
    public let publicKey: Data

    public init(publicKey: Data) {
        self.publicKey = publicKey
    }
}

/// The header names of the backup contract. Every backup request after `PUT /backups/auth` carries all three;
/// `PUT /backups/auth` itself carries only `id`.
public enum BackupHeader {
    /// Standard base64 of the 16-byte backupId.
    public static let id = "X-Backup-Id"
    /// Milliseconds since the Unix epoch, decimal.
    public static let timestamp = "X-Backup-Timestamp"
    /// Standard base64 of the 64-byte libsignal (XEdDSA) signature over the canonical string.
    public static let signature = "X-Backup-Signature"
}

/// Produces the signed headers for one backup request (MsgrProtocol's `BackupRequestSigner` over the Keychain-held auth
/// key). MsgrAPI holds no key and does no cryptography: it hands the signer the request's method, the path and query
/// exactly as they go on the wire, and the body bytes, and attaches whatever headers come back.
public protocol BackupRequestSigning: Sendable {
    /// The `X-Backup-Id`, `X-Backup-Timestamp` and `X-Backup-Signature` values for this request.
    func signedHeaders(method: String, pathAndQuery: String, body: Data) throws -> [String: String]
}
