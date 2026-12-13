import Foundation
import MsgrAPI
import MsgrCameraFeature
import MsgrConversationFeature
import MsgrProtocol
import MsgrStorage

/// The attachment parts of the composition root (MSGR-5.5-IOS): ONE encrypted attachment store, ONE object transport
/// and, on iOS, the live voice recorder.
extension AppEnvironment {
    /// Removes expired disappearing messages' files from `attachmentStore` (every store that runs `deleteExpired`).
    var attachmentFiles: any AttachmentFileRemoving {
        EncryptedAttachmentFileRemover(store: attachmentStore)
    }

    /// The App Group container's `attachments` (MSGR-4.21-IOS), or a fresh temporary directory in a DEBUG UI-test
    /// launch. Built once per process (`launch`), before any viewer or composer exists, so this is where the plaintext
    /// a dead process left behind is purged.
    static func makeAttachmentStore() -> EncryptedAttachmentStore {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return EncryptedAttachmentStore(root: UITestLaunchMode.attachmentRoot)
            }
        #endif
        let store = EncryptedAttachmentStore()
        purgeLeftoverPlaintext(store: store)
        return store
    }

    /// Deletes every plaintext copy a previous process could have left by dying mid-view or mid-send: the store's
    /// decrypted temp files (the container's `attachments/tmp`, never purged by iOS) and the conversation screen's
    /// scratch directories under `systemTemporary`, and (MSGR-9.6-IOS) the backup work directory's abandoned
    /// `restore-*` / `backup-*` runs — a killed restore's staged, decrypted archive lines — and (MSGR-31.2-IOS) the
    /// camera's capture directory, so a photo a killed app left is removed. Call only at cold launch, when nothing can
    /// be using them.
    static func purgeLeftoverPlaintext(
        store: EncryptedAttachmentStore,
        systemTemporary: URL = FileManager.default.temporaryDirectory
    ) {
        store.purgeTemporary()
        AttachmentScratch.purge(in: systemTemporary)
        BackupWorkDirectory.sweepAtLaunch(in: LiveBackupRunning.workDirectory(in: systemTemporary))
        CameraCaptureStore.purge(in: systemTemporary)
    }

    /// The background session on iOS (uploads and downloads finish while the app is backgrounded); `.shared` elsewhere.
    static func makeAttachmentTransport() -> any AttachmentObjectTransport {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                // A UI-test launch never reaches the network; it needs no background session either.
                return URLSessionAttachmentTransport()
            }
        #endif
        #if os(iOS)
            return BackgroundAttachmentTransport.shared
        #else
            return URLSessionAttachmentTransport()
        #endif
    }

    /// The live messaging pipeline for `credential`, wired to the ONE shared attachment store, object transport and
    /// download claims. Every caller (the conversation screen, New group, invite-link joins — MSGR-6.3-IOS) builds it
    /// here, so none can fall back to a private store or transport.
    func makeLiveMessaging(credential: DeviceCredential) -> LiveConversationMessaging {
        LiveConversationMessaging(
            database: database,
            keychain: keychain,
            baseURL: baseURL,
            credential: credential,
            preferences: { [preferences] in preferences.current() },
            linkMetadata: linkMetadata,
            // MSGR-20.2-IOS: an accepted send's outgoing cue, on the process's ONE player (nil on macOS), behind the
            // stored In-app sounds switch (MSGR-20.5-IOS).
            sounds: { [preferences] in Self.makeMessageSounds(setting: preferences) },
            // MSGR-28.1-IOS: an accepted send's share-sheet suggestion.
            donations: Self.makeConversationDonor(),
            profiles: profiles,
            transport: attachmentTransport,
            attachmentStore: attachmentStore,
            downloadClaims: attachmentDownloads,
            // MSGR-6.5-IOS: Add members' Contacts tab runs New message's Find contacts permission flow.
            contactDiscovery: makeContactDiscovery(credential: credential),
            openSettings: { Self.openSystemSettings() }
        )
    }

    /// MSGR-28.1-IOS: the live Intents donor on iOS; nothing on macOS or in a DEBUG UI-test launch (which must leave no
    /// suggestion behind on the simulator).
    static func makeConversationDonor() -> (any ConversationDonating)? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return nil
            }
        #endif
        #if os(iOS) && canImport(Intents)
            return IntentConversationDonor()
        #else
            return nil
        #endif
    }

    static func makeRecorder() -> (any VoiceRecording)? {
        #if os(iOS)
            AudioVoiceRecorder()
        #else
            nil
        #endif
    }
}
