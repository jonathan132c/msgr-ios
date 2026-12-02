import Foundation
import MsgrConversationFeature
import MsgrProtocol
import MsgrStorage

/// MSGR-28.4-IOS: the app side of the share extension's hand-off — reads the pending shares the extension's
/// `ShareOutbox` wrote into the encrypted store, opens a shared image into memory, and removes a share once it was
/// placed. Off the main actor (every call here touches the shared serial database queue). Nothing here logs.
struct ShareInboxDrain: Sendable {
    let database: @Sendable () throws(MsgrStorageError) -> MsgrDatabase
    let attachmentStore: EncryptedAttachmentStore

    /// Every pending share, oldest first.
    func pending() throws(MsgrStorageError) -> [PendingShare] {
        try PendingShareStore(database: database()).pending()
    }

    /// The conversation store the composer drafts are written through.
    func messages() throws(MsgrStorageError) -> MessageStore {
        try MessageStore(database: database())
    }

    /// Whether a shared image's sealed file is on disk — a cheap probe, nothing is read or decrypted.
    func imageFileExists(_ share: PendingShare) -> Bool {
        guard case let .image(file, _, _) = share.content, let url = attachmentStore.url(for: file.fileID) else {
            return false
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// A shared image as the composer's attachment draft, decrypted into MEMORY (`.data`), never a plaintext file.
    func openImage(_ share: PendingShare) throws -> AttachmentDraft {
        guard case let .image(file, contentType, byteCount) = share.content else { throw MsgrStorageError.readFailed }
        let bytes = try attachmentStore.read(file)
        return AttachmentDraft(
            content: .data(bytes),
            contentType: contentType,
            fileName: nil,
            byteCount: max(byteCount, Int64(bytes.count))
        )
    }

    /// Removes a placed share: its row first, then (an image's) sealed file — a file whose delete fails has no row
    /// left naming it, so the launch's orphan sweep removes it later.
    func remove(_ share: PendingShare) throws(MsgrStorageError) {
        try PendingShareStore(database: database()).delete(id: share.id)
        if case let .image(file, _, _) = share.content {
            try? attachmentStore.delete(fileID: file.fileID)
        }
    }
}

/// MSGR-28.4-IOS: places what the share extension handed over into the chosen conversations' composers, on every
/// launch and foreground of the unlocked tabs (`MainTabView`), the `NotificationRoute` pattern.
///
/// Invariants:
/// - Text and links are appended to the conversation's stored draft through `ConversationModel.placeSharedText` (the
///   MSGR-4.26-IOS `DraftStoreQueue`, so no screen's draft write races it), and the share is removed only AFTER the
///   draft is stored: a share that could not be placed stays pending for the next foreground, never lost silently.
/// - An image is held as its sealed reference (only its file's presence is checked) until that conversation's screen
///   opens; only then is it decrypted into memory (MSGR-11.207-IOS) and taken as the screen's pending attachment
///   (`ConversationModel.pickAttachment` → the preview sheet → Send → the existing encrypted `sendAttachment` path).
///   The share is removed only once the screen took it; one that cannot be decrypted then stays pending.
/// - It answers the conversation to open: the newest share's that was placed.
/// - Only a share no pass has tried yet closes an open conversation (`hasUntriedShare`), so one that cannot be
///   placed never closes the user's chat on every activation.
/// - Nothing here sends, logs or writes outside the encrypted store.
@MainActor
final class ShareInbox {
    static let shared = ShareInbox()

    /// A placed image's sealed reference — never its plaintext (MSGR-11.207-IOS).
    private struct HeldImage {
        let share: PendingShare
        let drain: ShareInboxDrain
    }

    private var images: [String: HeldImage] = [:]
    /// Every share a `placePending` pass has tried this launch (placed or not).
    private var triedShareIDs: Set<String> = []
    /// Images a screen's `takeImage` could not decrypt this launch: placed again only once they decrypt.
    private var undecryptableShareIDs: Set<String> = []
    /// The removal `takeImage` started last: the signal a test waits on (nothing in the app awaits it).
    private(set) var lastRemoval: Task<Void, Never>?

    /// Whether this launch drains shares: always, except a DEBUG UI-test launch that did not ask for a share fixture
    /// (`-msgr-ui-test-share`), whose throwaway store holds none and whose tabs must not wait on a store read.
    static var drainsShares: Bool {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return UITestLaunchMode.shareFixture() != nil
            }
        #endif
        return true
    }

    /// Whether a share is waiting that no `placePending` pass has tried yet (read off the main actor; an unreadable
    /// store answers no). A share a pass could not place (an unreadable image, a second image for a screen holding
    /// one) stays pending for a later pass but never answers yes again, so it closes an open conversation at most once.
    func hasUntriedShare(using drain: ShareInboxDrain) async -> Bool {
        let shares = try? await Task.detached(operation: { try drain.pending() }).value
        return shares?.contains { !triedShareIDs.contains($0.id) } == true
    }

    /// Places every pending share and answers the conversation to open (nil when nothing was placed).
    func placePending(using drain: ShareInboxDrain) async -> String? {
        guard let shares = try? await Task.detached(operation: { try drain.pending() }).value, !shares.isEmpty,
              let messages = try? await Task.detached(operation: { try drain.messages() }).value
        else { return nil }
        triedShareIDs.formUnion(shares.map(\.id))
        var target: String?
        for share in shares {
            let placed = await place(share, drain: drain, messages: messages)
            target = placed ? share.conversationID : target
        }
        return target
    }

    /// The shared image waiting for `conversationID`'s screen, decrypted now (off the main actor) and handed over once;
    /// its share is removed then. Nil, with the share left pending, when the sealed file cannot be read (that share is
    /// placed again only once it decrypts, so it never reopens its conversation empty-handed), or when the calling task
    /// was cancelled meanwhile — the screen went away — in which case the image is held again for its next opening.
    func takeImage(for conversationID: String) async -> AttachmentDraft? {
        guard let held = images.removeValue(forKey: conversationID) else { return nil }
        let drain = held.drain
        let share = held.share
        guard let draft = try? await Task.detached(operation: { try drain.openImage(share) }).value else {
            undecryptableShareIDs.insert(share.id)
            return nil
        }
        guard !Task.isCancelled else {
            if images[conversationID] == nil {
                images[conversationID] = held
            }
            return nil
        }
        lastRemoval = Task.detached { try? drain.remove(share) }
        return draft
    }

    private func place(_ share: PendingShare, drain: ShareInboxDrain, messages: MessageStore) async -> Bool {
        switch share.content {
        case let .text(text), let .url(text):
            guard await ConversationModel.placeSharedText(
                text, conversationID: share.conversationID, store: messages
            ) else { return false }
            _ = try? await Task.detached(operation: { try drain.remove(share) }).value
            return true
        case .image:
            if let held = images[share.conversationID] {
                // One image per screen at a time; a second stays pending for the next foreground.
                return held.share.id == share.id
            }
            // MSGR-11.207-IOS (MSGR-28.4-IOS review nit): every pending image used to be decrypted into memory here
            // and kept until its conversation opened. Only the sealed file's presence is checked now; the screen's
            // `takeImage` decrypts the one image it takes.
            // One a screen already failed to decrypt is placed only if it decrypts now, as before that change.
            let retried = undecryptableShareIDs.contains(share.id)
            guard await Task.detached(operation: {
                retried ? (try? drain.openImage(share)) != nil : drain.imageFileExists(share)
            }).value else { return false }
            undecryptableShareIDs.remove(share.id)
            images[share.conversationID] = HeldImage(share: share, drain: drain)
            return true
        }
    }
}

extension AppEnvironment {
    /// The share inbox's drain over the ONE shared database and attachment store.
    var shareInboxDrain: ShareInboxDrain {
        let launchDatabase = database
        return ShareInboxDrain(
            database: { () throws(MsgrStorageError) in try launchDatabase.database() },
            attachmentStore: attachmentStore
        )
    }
}
