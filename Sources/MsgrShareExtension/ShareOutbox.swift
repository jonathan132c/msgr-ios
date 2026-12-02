import Foundation
import MsgrCore
import MsgrProtocol
import MsgrStorage

/// Why the share outbox refused or failed (MSGR-28.4-IOS). Payload-free: no case ever carries shared content.
public enum ShareOutboxError: Error, Equatable, Sendable {
    /// Nothing the share sheet handed over is text, a web link or an image.
    case nothingToShare
    /// The image is over the attachment cap (`AttachmentLimits`); nothing was sealed.
    case tooLarge
    /// The chosen conversation no longer exists or can no longer be shared into (a message request or blocked,
    /// MSGR-11.207-IOS); nothing was written.
    case conversationNotFound
    /// The share was stopped (the user cancelled, or the system is ending the extension); nothing was written.
    case cancelled
    /// The image could not be read or sealed, or the store refused the write; nothing was written.
    case failed
}

/// An image the share sheet handed over, already sealed into the encrypted attachment store under a fresh per-file
/// key, with no row naming it yet. Only its name and key material exist in memory, never its bytes.
public struct StagedImage: Equatable, Sendable {
    public let file: AttachmentLocalFile
    public let contentType: String
    public let byteCount: Int64

    public init(file: AttachmentLocalFile, contentType: String, byteCount: Int64) {
        self.file = file
        self.contentType = contentType
        self.byteCount = byteCount
    }
}

/// One item of a share, ready for the outbox.
public enum ShareItem: Equatable, Sendable {
    case text(String)
    case url(URL)
    case image(StagedImage)
}

/// MSGR-28.4-IOS: the ONE owned hand-off path from the share extension to the app — the SOLE writer of shared content.
///
/// EVERY share entry route — the share sheet's conversation picker today, and the later direct-share suggestion route —
/// must hand its content to `stage` / `submit`, never write it anywhere itself. What it writes:
/// - an image is streamed (one chunk in memory) from the share sheet's file straight into
///   `EncryptedAttachmentStore.storeOutgoing(fileAt:)`: sealed under a fresh per-file key into the App Group
///   container's attachment store, `FileProtectionType.complete` and excluded from backup. No plaintext copy is made.
/// - text, links, and each image's per-file key and nonce go ONLY into the SQLCipher database's `pending_shares`
///   rows (`PendingShareStore.insert`), all of one share in ONE transaction — never a sidecar file, defaults or a log.
///
/// Nothing here transmits: this module declares no MsgrAPI edge and imports none (ShareExtensionIsolationTests). The
/// app drains the rows and
/// places the content into the chosen conversation's composer, and Send goes through the app's existing encrypted
/// `MessageSender` path. A cancelled, aborted or failed share writes no row and deletes every file it sealed. Nothing
/// here logs (SwiftLint `no_logging_in_share_extension`).
public final class ShareOutbox: Sendable {
    private let shares: PendingShareStore
    private let attachments: EncryptedAttachmentStore

    public init(shares: PendingShareStore, attachmentStore: EncryptedAttachmentStore) {
        self.shares = shares
        attachments = attachmentStore
    }

    /// Seals the image at `url` (`contentType` must be `image/*`) into the encrypted store and returns it staged. A
    /// file over the cap is refused before anything is sealed. `isCancelled` is asked once the file is sealed: when the
    /// share was stopped meanwhile, the sealed file is deleted and `.cancelled` thrown, so an abort mid-image leaves no
    /// file behind.
    public func stage(
        imageAt url: URL,
        contentType: String,
        isCancelled: () -> Bool = { false }
    ) throws(ShareOutboxError) -> StagedImage {
        guard contentType.lowercased().hasPrefix("image/") else { throw .nothingToShare }
        let size: Int64
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        } catch {
            throw .failed
        }
        guard size > 0 else { throw .failed }
        guard AttachmentLimits.fits(plaintextCount: size) else { throw .tooLarge }
        let file: AttachmentLocalFile
        do {
            file = try attachments.storeOutgoing(fileAt: url)
        } catch {
            throw .failed
        }
        let staged = StagedImage(file: file, contentType: contentType.lowercased(), byteCount: size)
        if isCancelled() {
            discard([.image(staged)])
            throw .cancelled
        }
        return staged
    }

    /// Writes `items` as pending shares for `conversationID` in ONE transaction. Blank text is dropped; a share with
    /// nothing left is `.nothingToShare`. When `isCancelled` answers true before the write, or the write fails, every
    /// staged image of `items` is deleted and nothing is written.
    public func submit(
        _ items: [ShareItem],
        conversationID: String,
        isCancelled: () -> Bool = { false }
    ) throws(ShareOutboxError) {
        let contents = items.compactMap(Self.content(of:))
        guard !contents.isEmpty else {
            discard(items)
            throw .nothingToShare
        }
        guard !isCancelled() else {
            discard(items)
            throw .cancelled
        }
        do {
            try shares.insert(contents, conversationID: conversationID)
        } catch {
            discard(items)
            throw error == .conversationNotFound ? .conversationNotFound : .failed
        }
    }

    /// Deletes the sealed files of `items`' staged images (a stopped or failed share). Text and links were never
    /// written.
    public func discard(_ items: [ShareItem]) {
        for case let .image(staged) in items {
            try? attachments.delete(fileID: staged.file.fileID)
        }
    }

    private static func content(of item: ShareItem) -> PendingShare.Content? {
        switch item {
        case let .text(text):
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .text(text)
        case let .url(url):
            .url(url.absoluteString)
        case let .image(staged):
            .image(file: staged.file, contentType: staged.contentType, byteCount: staged.byteCount)
        }
    }
}
