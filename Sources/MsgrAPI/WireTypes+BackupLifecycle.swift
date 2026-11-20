import Foundation

// The secure-backup lifecycle bodies of MSGR-1.12-SERVER's contract (MSGR-9.7-IOS; src/backups/routes.ts
// `GET /v1/backups/info`, `DELETE /v1/backups`). Field names are the wire names verbatim
// (`msgr-server-backups-info-response-v1`); the server serializes its times with `Date.toISOString()`.

/// `GET /backups/info` response. `archiveBytes`, `archiveUpdatedAt` and `archiveDownloadUrl` are OMITTED (never null)
/// until an archive was uploaded; every other field is always present. An unknown `tier` spelling is refused.
public struct BackupInfoResponse: Codable, Equatable, Sendable {
    public let tier: BackupServiceTier
    /// ISO-8601 (`2026-10-12T09:00:00.000Z`).
    public let createdAt: String
    /// ISO-8601.
    public let lastUsedAt: String
    public let archiveBytes: Int64?
    /// ISO-8601: when the server last acknowledged an archive PUT for this backup.
    public let archiveUpdatedAt: String?
    /// A presigned GET of the archive (a bearer credential until it expires; never logged or stored).
    public let archiveDownloadUrl: String?
    public let mediaCount: Int64
    public let mediaBytes: Int64

    public init(
        tier: BackupServiceTier,
        createdAt: String,
        lastUsedAt: String,
        archiveBytes: Int64? = nil,
        archiveUpdatedAt: String? = nil,
        archiveDownloadUrl: String? = nil,
        mediaCount: Int64,
        mediaBytes: Int64
    ) {
        self.tier = tier
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.archiveBytes = archiveBytes
        self.archiveUpdatedAt = archiveUpdatedAt
        self.archiveDownloadUrl = archiveDownloadUrl
        self.mediaCount = mediaCount
        self.mediaBytes = mediaBytes
    }

    /// `archiveUpdatedAt` as a date: the server-verified time of the last stored archive, nil before the first one
    /// (or when the server sent something that is not an ISO-8601 instant).
    public var archiveUpdatedDate: Date? {
        archiveUpdatedAt.flatMap(Self.parse)
    }

    /// Parses `Date.toISOString()` output (fractional seconds) or a whole-second ISO-8601 instant.
    static func parse(_ text: String) -> Date? {
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            return date
        }
        return try? Date(text, strategy: Date.ISO8601FormatStyle())
    }
}
