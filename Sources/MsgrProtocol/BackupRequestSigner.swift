import CryptoKit
import Foundation
import MsgrAPI

/// Signs secure-backup requests (MSGR-9.3-IOS; the contract of docs/secure-backups.md, verified by MSGR-9.1-SERVER).
///
/// Every backup request after `PUT /backups/auth` carries `X-Backup-Id` (standard base64 of `backupId`),
/// `X-Backup-Timestamp` (milliseconds, from the injected clock) and `X-Backup-Signature`: standard base64 of the
/// LibSignalClient (XEdDSA) signature by the auth private key over the UTF-8 canonical string
/// `<METHOD>\n<path and query>\n<timestamp>\n<lowercase hex SHA-256 of the body>`.
///
/// The signature is LibSignalClient's; SHA-256 is CryptoKit's digest of the body (a hash the server recomputes, never a
/// key). Nothing here logs, and the signer keeps only the derived keys, never the recovery key.
public struct BackupRequestSigner: BackupRequestSigning {
    /// Milliseconds since the Unix epoch.
    public typealias Clock = @Sendable () -> Int64

    /// The wall clock in milliseconds.
    public static let systemClock: Clock = { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }

    private let keys: BackupKeys
    private let now: Clock

    public init(keys: BackupKeys, now: @escaping Clock = systemClock) {
        self.keys = keys
        self.now = now
    }

    /// The exact bytes signed for one request.
    public static func canonicalString(method: String, pathAndQuery: String, timestamp: Int64, body: Data) -> Data {
        let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        return Data("\(method.uppercased())\n\(pathAndQuery)\n\(timestamp)\n\(digest)".utf8)
    }

    public func signedHeaders(method: String, pathAndQuery: String, body: Data) throws -> [String: String] {
        let timestamp = now()
        let message = Self.canonicalString(method: method, pathAndQuery: pathAndQuery, timestamp: timestamp, body: body)
        let signature: Data
        do {
            signature = try keys.authPrivateKey().generateSignature(message: message)
        } catch {
            throw BackupKeyError.cryptoUnavailable
        }
        return [
            BackupHeader.id: keys.backupId.base64EncodedString(),
            BackupHeader.timestamp: String(timestamp),
            BackupHeader.signature: signature.base64EncodedString(),
        ]
    }
}
