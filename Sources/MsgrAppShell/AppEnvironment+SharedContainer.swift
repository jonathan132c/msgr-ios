import Foundation
import MsgrNotificationService
import MsgrProtocol
import MsgrSecurity
import MsgrStorage

/// MSGR-4.21-IOS: the composition root's App Group parts. The encrypted store lives in the container the app shares
/// with its Notification Service Extension (a second process with its own connection, in rollback-journal mode); live
/// delivery
/// processes each envelope under the same `CrossProcessLock` the extension takes (`deliveryLock`), and an older
/// install's files are moved into the container inside the launch open, before anything reads them.
extension AppEnvironment {
    /// The production launch open over the App Group container `root` (`LaunchDatabase`'s body, kept here so tests can
    /// drive the real sequence over temporary directories). In order:
    /// 1. MSGR-4.21-IOS: an older install's `msgr.sqlite` (+ sidecars) and `attachments/` under `legacyRoot` (the app's
    ///    Application Support; nil skips the move) are moved into the container (`SharedContainerMigrator`:
    ///    move-if-absent, destination wins, re-run until it succeeds).
    /// 2. MSGR-11.86-IOS: right after that move the attachment store's decrypted-temp directory is purged AGAIN — the
    ///    cold-launch purge in `makeAttachmentStore` ran before the move, so a dead older process's plaintext under
    ///    Application Support's `attachments/tmp` would otherwise survive in the container until the next launch (a
    ///    move a failed earlier attempt left half done is covered too). Only `tmp/` is cleared; sealed files are never
    ///    touched. Nothing in this process can be using a temp file yet: none is exported before the database this
    ///    open returns.
    /// 3. The database is opened; MSGR-5.3-IOS: what expired while the app was closed is deleted before any consumer
    ///    (the chat list first) can read it. MSGR-11.86-IOS: the injected clock is sampled AFTER opening, so messages
    ///    expiring during migration or opening are included; MSGR-23.3-IOS: stories past their 24 h expiry are deleted
    ///    on the stories clock (`storyNow`); MSGR-11.25-IOS: then orphaned files are swept.
    /// 4. MSGR-11.86-IOS: `extension_notified` markers whose message is gone (expired above, deleted, reported) are
    ///    pruned, so the table never outgrows the messages it describes. Best effort: a failed prune leaves the markers
    ///    for the next launch and never fails the open.
    static func openSharedStore(
        root: URL,
        legacyRoot: URL?,
        keychain: any KeychainStoring,
        attachmentStore: EncryptedAttachmentStore,
        now: @Sendable () -> Date = { Date() },
        storyNow: @Sendable () -> Int64 = { AppEnvironment.storyNow() }
    ) throws(MsgrStorageError) -> MsgrDatabase {
        if let legacyRoot {
            try SharedContainerMigrator(legacyRoot: legacyRoot, sharedRoot: root).migrate()
            attachmentStore.purgeTemporary()
        }
        let database = try MsgrDatabase.open(at: SharedContainer.databaseURL(in: root), keychain: keychain)
        let files = EncryptedAttachmentFileRemover(store: attachmentStore)
        let now = now()
        ExpiryJob.purge(database, attachmentFiles: files, now: now)
        StoryExpiryJob.purge(database, attachmentFiles: files, now: storyNow())
        files.removeOrphans(in: database, now: now)
        try? MessageStore(database: database).pruneExtensionNotified()
        // MSGR-19.5-IOS: an owed reaction announced, or older than the extension's lookback, is never announced again.
        let lookback = TimeInterval(ExtensionDelivery.appStoredLookback.components.seconds)
        try? MessageStore(database: database).pruneReactionNotifications(
            receivedBefore: Int64(now.addingTimeInterval(-lookback).timeIntervalSince1970 * 1000)
        )
        MessageStore(database: database).notificationBannerHandoff().pruneRevocations()
        return database
    }

    /// The cross-process lock the app's delivery shares with the extension; nil without the App Group container, and
    /// off iOS (there is no extension on macOS, where `swift test` runs).
    static func makeDeliveryLock() -> CrossProcessLock? {
        #if os(iOS)
            guard let root = try? SharedContainer.url() else { return nil }
            return CrossProcessLock(url: SharedContainer.deliveryLockURL(in: root))
        #else
            return nil
        #endif
    }
}
