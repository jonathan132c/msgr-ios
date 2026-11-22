import Foundation
import MsgrProtocol
import MsgrSecurity
import MsgrStorage

/// The launch-time builders of the shared database and Keychain (kept apart from the screen factories in
/// AppEnvironment.swift). Only `AppEnvironment.launch` calls them, exactly once per process.
extension AppEnvironment {
    static func makeDatabase(
        keychain: any KeychainStoring,
        attachmentStore: EncryptedAttachmentStore
    ) -> LaunchDatabase {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                let files = EncryptedAttachmentFileRemover(store: attachmentStore)
                return LaunchDatabase { () throws(MsgrStorageError) in
                    let database = try UITestLaunchMode.openSeededDatabase(
                        keychain: keychain,
                        attachmentStore: attachmentStore
                    )
                    ExpiryJob.purge(database, attachmentFiles: files, now: Date())
                    StoryExpiryJob.purge(database, attachmentFiles: files, now: storyNow())
                    files.removeOrphans(in: database, now: Date())
                    try? MessageStore(database: database).pruneExtensionNotified()
                    MessageStore(database: database).notificationBannerHandoff().pruneRevocations()
                    return database
                }
            }
        #endif
        // MSGR-4.21-IOS: the store lives in the App Group container; no container is a loud failure, never a fallback.
        // `openSharedStore` (AppEnvironment+SharedContainer.swift) migrates, purges legacy plaintext, opens, deletes
        // expired messages and stories (MSGR-5.3-IOS, MSGR-23.3-IOS), sweeps orphans and prunes stale markers.
        return LaunchDatabase { () throws(MsgrStorageError) in
            try openSharedStore(
                root: SharedContainer.url(),
                legacyRoot: SharedContainerMigrator.applicationSupport(),
                keychain: keychain,
                attachmentStore: attachmentStore
            )
        }
    }

    /// The real Keychain, its extension-shared items in the app + extension's shared access group (MSGR-4.21-IOS):
    /// older SHARED items are moved to AfterFirstUnlockThisDeviceOnly at every launch until all are
    /// (`KeychainAccessibilityMigration`: in place, idempotent; an item still unreadable on a locked phone is retried
    /// at the next launch). The app-only items (the secure-backup keys) stay WhenUnlockedThisDeviceOnly in the app's
    /// own default group and are never migrated (MSGR-11.86-IOS).
    static func makeKeychain() -> any KeychainStoring {
        #if DEBUG
            if let keychain = UITestLaunchMode.keychain() {
                return keychain
            }
        #endif
        let keychain = MsgrKeychain(accessGroup: MsgrKeychain.sharedAccessGroup)
        KeychainAccessibilityMigration.run(on: keychain)
        return keychain
    }
}
