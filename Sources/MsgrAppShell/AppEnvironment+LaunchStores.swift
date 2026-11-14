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
        let files = EncryptedAttachmentFileRemover(store: attachmentStore)
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return LaunchDatabase { () throws(MsgrStorageError) in
                    let database = try UITestLaunchMode.openSeededDatabase(
                        keychain: keychain,
                        attachmentStore: attachmentStore
                    )
                    ExpiryJob.purge(database, attachmentFiles: files, now: Date())
                    files.removeOrphans(in: database, now: Date())
                    return database
                }
            }
        #endif
        // MSGR-5.3-IOS: what expired while the app was closed is deleted inside the one open, before any consumer
        // (the chat list first) can read it. MSGR-11.25-IOS: then the files no row names any more (an earlier removal
        // that failed after its commit) — inside the open, before anything in this process can be writing a new one.
        // MSGR-4.21-IOS: the store lives in the App Group container; an older install's Application Support files are
        // moved there first (idempotent, re-run until it succeeds), and no container is a loud failure, never a
        // fallback.
        return LaunchDatabase { () throws(MsgrStorageError) in
            let root = try SharedContainer.url()
            try migrateLegacyStore(into: root)
            let database = try MsgrDatabase.open(at: SharedContainer.databaseURL(in: root), keychain: keychain)
            ExpiryJob.purge(database, attachmentFiles: files, now: Date())
            files.removeOrphans(in: database, now: Date())
            return database
        }
    }

    /// The real Keychain in the app + extension's shared access group (MSGR-4.21-IOS), its older items moved to
    /// AfterFirstUnlockThisDeviceOnly at every launch until all are (`KeychainAccessibilityMigration`: in place,
    /// idempotent; an item still unreadable on a locked phone is retried at the next launch).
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
