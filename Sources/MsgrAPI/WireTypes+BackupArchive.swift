import Foundation

// The secure-backup archive upload route of MSGR-9.1-SERVER (MSGR-9.4-IOS; src/backups/routes.ts
// `POST /v1/backups/upload-url`). The relay presigns a PUT of exactly `contentLength` bytes to the backup's archive
// object; it never sees the archive key or a plaintext byte.

/// `POST /backups/upload-url` request: the EXACT sealed object length (nonce included). The server answers 413 above
/// the backup's tier cap (100 MiB free) — the client refuses before asking.
public struct BackupUploadURLRequest: Codable, Equatable, Sendable {
    public let contentLength: Int64

    public init(contentLength: Int64) {
        self.contentLength = contentLength
    }
}

/// `POST /backups/upload-url` response: the presigned PUT URL and the headers the PUT must carry unchanged
/// (`content-length` is inside the signature).
public struct BackupUploadURLResponse: Codable, Equatable, Sendable {
    public let uploadUrl: String
    public let uploadHeaders: [String: String]

    public init(uploadUrl: String, uploadHeaders: [String: String]) {
        self.uploadUrl = uploadUrl
        self.uploadHeaders = uploadHeaders
    }
}

/// Where one backup archive goes, validated: an https URL and the signed headers (never an Authorization header).
public struct BackupUploadTarget: Equatable, Sendable {
    public let url: URL
    public let headers: [String: String]

    public init(url: URL, headers: [String: String]) {
        self.url = url
        self.headers = headers
    }
}
