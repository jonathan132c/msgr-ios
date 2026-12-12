import Foundation
import MsgrCameraFeature
import MsgrConversationFeature
import MsgrDesign
import MsgrProtocol
import MsgrSecurity
import MsgrStorage
#if canImport(UserNotifications)
    import UserNotifications
#endif

/// MSGR-32.8-IOS: the notification center as the wipe empties it, so the erase is testable without
/// `UNUserNotificationCenter` (which a headless `swift test` cannot observe).
protocol NotificationClearing: Sendable {
    func removeAllDelivered()
    func removeAllPending()
}

#if canImport(UserNotifications)
    /// The live center: every delivered and pending notification of the app (message previews can sit in both).
    struct LiveNotificationClearing: NotificationClearing {
        func removeAllDelivered() {
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        }

        func removeAllPending() {
            UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        }
    }
#endif

/// MSGR-32.8-IOS: THE routine that erases a linked iPad. The unlink notice, the unlinked-credential rejection and the
/// confirmed "Unlink this iPad" all end here (through `DeviceUnlink`, the one coordinator); there is no second copy.
///
/// Invariants:
/// - It erases the encrypted database (`msgr.sqlite` and every sidecar), every Keychain item (both access groups), the
///   attachment directory (sealed files, the outbox and the decrypted-temp directory), the delivery lock, the camera's
///   capture directory and the other plaintext scratch, the camera's HD-default memo, the in-memory caches and every
///   delivered and pending notification. The appearance choice (`msgr.appearance.choice`) is a per-device preference
///   about this iPad, not the account, and is kept.
/// - Order: the device credential goes FIRST (the device stops being registered), then the `dbKey` (the SQLCipher file
///   is crypto-erased even if a later step fails), then every other Keychain item, then the files, then the caches.
/// - It is idempotent and resumable: a durable marker (`msgr.unlink-pending` in the container root) is written BEFORE
///   anything is deleted and removed only when everything is gone, so a wipe a crash or a failed delete interrupted
///   finishes at the next launch (`resumeIfPending`, before routing). A missing item or file counts as erased.
/// - Nothing here logs a key, path or id, and nothing carries one in a result: it answers only whether it is complete.
struct DeviceWipe: Sendable {
    /// The marker's file name under the container root.
    static let markerName = "msgr.unlink-pending"

    /// The container root the database, attachments and delivery lock live under (`SharedContainer.url()`).
    let root: URL
    let keychain: any KeychainStoring
    /// The app's temporary directory (the camera's `msgr-camera` and the scratch directories).
    let temporaryDirectory: URL
    /// Forgets the standard-defaults memo the camera's HD default is cached in.
    let clearDefaults: @Sendable () -> Void
    /// Empties the in-memory caches of the erased account (the Privacy cache, the avatar decoder). The main-actor
    /// notification tap route is cleared by `DeviceUnlink`, which owns the wipe's call.
    let clearMemory: @Sendable () -> Void
    let notifications: (any NotificationClearing)?

    /// The marker file under `root`.
    var markerURL: URL {
        root.appendingPathComponent(Self.markerName, isDirectory: false)
    }

    /// Whether an earlier wipe was interrupted.
    var isPending: Bool {
        FileManager.default.fileExists(atPath: markerURL.path)
    }

    /// How an erase ended.
    enum Result: Equatable, Sendable {
        /// Every item and file is gone and the marker was removed.
        case complete
        /// The erase ran (the credential and `dbKey` went first) but something is left: the marker stays.
        case incomplete
        /// The marker could not be written, so NOTHING was deleted: the device still holds its account.
        case notStarted
    }

    /// Erases everything. A marker that cannot be written aborts before anything is deleted (`.notStarted`): an erase
    /// without it could not be resumed, while the untouched credential lets a later trigger start the wipe again.
    func erase() -> Result {
        guard begin() else { return .notStarted }
        var complete = eraseKeychain()
        complete = eraseFiles() && complete
        eraseCaches()
        if complete {
            complete = remove(markerURL)
        }
        return complete ? .complete : .incomplete
    }

    /// Writes the durable marker (again, when it is already there); false when it cannot be written, so nothing may be
    /// stopped or deleted. `DeviceUnlink` calls it before it stops any service.
    func begin() -> Bool {
        FileManager.default.createFile(atPath: markerURL.path, contents: Data())
    }

    /// `erase()`, answering only whether it is complete.
    @discardableResult
    func run() -> Bool {
        erase() == .complete
    }

    /// Finishes a wipe an earlier run did not (the marker is there); true when none was pending or it completed now.
    @discardableResult
    func resumeIfPending() -> Bool {
        guard isPending else { return true }
        return run()
    }

    // MARK: - Steps

    /// The credential, then the database key, then every other item: `MsgrKeychain` routes each to its own group.
    private func eraseKeychain() -> Bool {
        let first: [KeychainItem] = [.deviceCredential, .dbKey]
        var complete = true
        for item in first + KeychainItem.allCases.filter({ !first.contains($0) }) {
            do {
                try keychain.delete(item)
            } catch {
                complete = false
            }
        }
        return complete
    }

    private func eraseFiles() -> Bool {
        let databaseURL = SharedContainer.databaseURL(in: root)
        var urls = MsgrDatabase.fileURLs(at: databaseURL)
        urls.append(SharedContainer.attachmentsURL(in: root))
        urls.append(SharedContainer.deliveryLockURL(in: root))
        urls.append(CameraCaptureStore.directory(in: temporaryDirectory))
        // The plaintext scratch (a picked file's copy, a voice recording) counts like every other file.
        for name in [AttachmentScratch.outgoingName, AttachmentScratch.voiceName] {
            urls.append(AttachmentScratch.directory(name, in: temporaryDirectory))
        }
        var complete = true
        for url in urls {
            complete = remove(url) && complete
        }
        // The sweep skips everything while a backup or restore holds the ownership, so what it left is re-checked.
        let backups = LiveBackupRunning.workDirectory(in: temporaryDirectory)
        BackupWorkDirectory.sweepAtLaunch(in: backups)
        return !holdsBackupRuns(backups) && complete
    }

    /// Whether a backup (`backup-*`) or restore (`restore-*`) run directory is still in `directory`.
    private func holdsBackupRuns(_ directory: URL) -> Bool {
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))
        return (entries ?? []).contains { entry in
            ["backup-", "restore-"].contains(where: entry.lastPathComponent.hasPrefix)
        }
    }

    private func eraseCaches() {
        clearDefaults()
        clearMemory()
        notifications?.removeAllDelivered()
        notifications?.removeAllPending()
    }

    /// Removes `url` when it exists; a path that is already gone is erased.
    private func remove(_ url: URL) -> Bool {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return true }
        do {
            try manager.removeItem(at: url)
            return true
        } catch {
            return false
        }
    }
}

extension DeviceWipe {
    /// The production wipe over the App Group container, or nil without one (an unentitled build has nothing to erase
    /// there and never invents a second location).
    static func live(
        keychain: any KeychainStoring,
        preferences: PrivacyPreferencesCache,
        profiles: ProfileHub
    ) -> DeviceWipe? {
        guard let root = try? SharedContainer.url() else { return nil }
        #if canImport(UserNotifications)
            let notifications: (any NotificationClearing)? = LiveNotificationClearing()
        #else
            let notifications: (any NotificationClearing)? = nil
        #endif
        return DeviceWipe(
            root: root,
            keychain: keychain,
            temporaryDirectory: FileManager.default.temporaryDirectory,
            clearDefaults: defaultsCleaner(),
            clearMemory: memoryCleaner(preferences: preferences, profiles: profiles),
            notifications: notifications
        )
    }

    /// The in-memory caches an erased account leaves: the Privacy preferences, the profile services built over the
    /// retired database, and the decoded profile pictures. One function, so the wipe and its tests share it.
    static func memoryCleaner(
        preferences: PrivacyPreferencesCache,
        profiles: ProfileHub
    ) -> @Sendable () -> Void {
        {
            preferences.forget()
            profiles.forget()
            MsgrAvatarDecoder.clearCache()
        }
    }

    /// The camera HD default's memo in the standard defaults (or `suiteName`'s suite in tests), forgotten.
    static func defaultsCleaner(suiteName: String? = nil) -> @Sendable () -> Void {
        {
            let defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
            defaults.removeObject(forKey: DefaultsHDDefaultMemo.key)
        }
    }
}
