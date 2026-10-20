import Foundation

/// The conversation screen's LOCAL access to stored attachment files (MSGR-5.5-IOS): decrypting one to show it, and
/// consuming a view-once photo. Never the network — that is `ConversationMessaging` — so a UI-test launch can use the
/// real encrypted store offline. The shell fills it with `EncryptedAttachmentStore` + `MessageStore`.
///
/// Invariants for implementations: plaintext is returned in memory or as a `.complete`-protected temp file the screen
/// hands back to `closeTempFile` when its viewer closes. `openViewOnce` CONSUMES the photo as it opens it: it reads the
/// bytes into memory, deletes the file FIRST and only then marks the row consumed, so "View-once photo · opened" can
/// never show while the file still exists, and a process killed while the viewer is up cannot show it again.
public protocol ConversationAttachmentAccess: Sendable {
    /// The decrypted bytes of an image (a thumbnail, the MSGR-5.9-IOS image viewer). Never a view-once photo: only
    /// `openViewOnce` reads one, consuming it.
    func imageData(messageID: String, position: Int) async throws -> Data
    /// Decrypts the file to a protected temp file (Quick Look, the audio player).
    func openTempFile(messageID: String, position: Int) async throws -> URL
    /// Deletes a temp file `openTempFile` returned.
    func closeTempFile(_ url: URL) async
    /// The view-once photo of `messageID`, consumed by this call (file deleted, then row marked consumed); throws
    /// once it was consumed, and when the delete fails (the photo is then not shown).
    func openViewOnce(messageID: String) async throws -> Data
    /// A voice message's 24 bars, computed once from its decoded samples and stored.
    func waveform(messageID: String) async throws -> [UInt8]
}

/// No local files: previews, tests that do not exercise attachments, a shell without a database.
public struct NoopConversationAttachmentAccess: ConversationAttachmentAccess {
    /// Thrown by every read: there is nothing to read.
    public struct Unavailable: Error {}

    public init() {}

    public func imageData(messageID _: String, position _: Int) async throws -> Data {
        throw Unavailable()
    }

    public func openTempFile(messageID _: String, position _: Int) async throws -> URL {
        throw Unavailable()
    }

    public func closeTempFile(_: URL) async {}

    public func openViewOnce(messageID _: String) async throws -> Data {
        throw Unavailable()
    }

    public func waveform(messageID _: String) async throws -> [UInt8] {
        throw Unavailable()
    }
}
