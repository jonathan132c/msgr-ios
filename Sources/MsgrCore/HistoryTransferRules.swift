import Foundation

/// The linked-device history transfer policy (MSGR-7.6-IOS, docs/history-transfer.md): which history a phone-approved
/// transfer carries, and the archive's declared limits shared with the desktop importer (MSGR-12.8-DESKTOP).
///
/// Invariants:
/// - Every text message is carried; media only when its MESSAGE timestamp is at or after `mediaCutoff` — exactly
///   `mediaWindowDays` (45) days before the link session started (`>=`, so a message at the cutoff millisecond is in
///   and one a millisecond earlier stays on the phone).
/// - Only a stored, non-view-once ordinary file is eligible media: pending, failed and consumed rows have no file to
///   send, and a view-once photo is never copied to another device.
/// - The archive key is a fresh 32-byte one-time key per approved session; the archive expires `expirySeconds` after
///   it was created, and each part upload is tried at most `maxUploadAttempts` times.
public enum HistoryTransferRules {
    /// The archive / key-exchange contract version.
    public static let version = 1
    /// How many days of media a transfer carries.
    public static let mediaWindowDays = 45
    /// `mediaWindowDays` in milliseconds.
    public static let mediaWindowMilliseconds: Int64 = .init(mediaWindowDays) * 86_400_000
    /// The one-time archive key's length.
    public static let archiveKeyBytes = 32
    /// Plaintext bytes per sealed chunk (the chunked AEAD of docs/content-schema.md).
    public static let chunkPlaintextBytes = AttachmentLimits.chunkSize
    /// How long the relay keeps an archive, and the importer accepts one, after it was created.
    public static let expirySeconds: Int64 = 86400
    /// The most attempts one part upload gets before the transfer fails (safely: nothing is half-approved).
    public static let maxUploadAttempts = 3

    /// The first message timestamp (ms-epoch) whose media is carried, for a link session that started at
    /// `linkSessionStart` (ms-epoch).
    public static func mediaCutoff(linkSessionStart: Int64) -> Int64 {
        linkSessionStart - mediaWindowMilliseconds
    }

    /// Whether a message sent at `messageTimestamp` carries its media in a transfer whose cutoff is `cutoff`.
    public static func includesMedia(messageTimestamp: Int64, cutoff: Int64) -> Bool {
        messageTimestamp >= cutoff
    }

    /// Whether an attachment row is eligible media: a stored, non-view-once ordinary file (`role` "file").
    public static func isEligibleMedia(state: String, viewOnce: Bool, role: String) -> Bool {
        state == "stored" && !viewOnce && role == "file"
    }

    /// When an archive created at `createdAt` (ms-epoch) expires.
    public static func expiresAt(createdAt: Int64) -> Int64 {
        createdAt + expirySeconds * 1000
    }
}
