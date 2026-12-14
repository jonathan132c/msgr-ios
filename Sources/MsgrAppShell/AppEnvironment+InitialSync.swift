import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrRegistration
import MsgrSecurity
import MsgrSettingsFeature
import MsgrStorage

/// The linked device's initial-sync wiring (MSGR-32.13-IOS, docs/linked-initial-state.md "Consumer").
extension AppEnvironment {
    /// The process-wide announcement the production `LinkedStateImporter` publishes to and the shell's model reads.
    static let initialStateProgressFeed = InitialStateProgressFeed()

    var initialStateProgress: InitialStateProgressFeed {
        Self.initialStateProgressFeed
    }

    /// The importer the delivery stack's `EnvelopeProcessor` hands the primary's chunks to: only on a linked device
    /// (device id >= 2); the phone keeps its `LinkedStateSnapshotCoordinator` and never imports.
    func makeSnapshotChunkHandler(
        credential: DeviceCredential,
        database: MsgrDatabase
    ) -> (any SnapshotChunkHandling)? {
        guard credential.deviceId >= DeviceLinkExchange.minimumLinkedDeviceId else { return nil }
        return LinkedStateImporter(store: LinkedStateImportStore(database: database), progress: initialStateProgress)
    }

    /// The initial-sync model of a linked device's shell, or nil for the primary (it has nothing to wait for). The
    /// completion marker is read inside `resume()` off the main actor, so a device that already imported never shows
    /// the overlay and sends nothing. A DEBUG UI-test launch gets the in-process stub (`UITestInitialSync`), never the
    /// network. `privacy` is reloaded (and its Username row refreshed) once the import landed, since the import wrote
    /// the stored preferences behind its in-memory copy, and `history` (MSGR-32.14-IOS) is told AFTER that reload that
    /// the initial state is in, so a held history decision may run.
    @MainActor
    func makeInitialSync(
        credential: DeviceCredential,
        privacy: PrivacySettingsModel?,
        history: HistoryImportCoordinator?
    ) -> InitialSyncModel? {
        guard credential.deviceId >= DeviceLinkExchange.minimumLinkedDeviceId else { return nil }
        let launchDatabase = database
        let progress = initialStateProgress
        let request: @Sendable () async -> Void
        #if DEBUG
            if UITestLaunchMode.isActive() {
                guard let stub = UITestInitialSync.requested(database: launchDatabase, progress: progress) else {
                    return nil
                }
                request = { await stub.request() }
                // MSGR-32.4-IOS: the account-state channel's stub (production gate + publisher, recording sender).
                _ = UITestAccountState.startIfRequested(
                    database: launchDatabase,
                    credential: credential,
                    progress: progress
                )
            } else {
                request = makeSnapshotRequester(credential: credential)
            }
        #else
            request = makeSnapshotRequester(credential: credential)
        #endif
        return InitialSyncModel(
            isComplete: {
                let read = Task.detached(priority: .userInitiated) {
                    (try? LinkedStateImportStore(database: launchDatabase.database()).isInitialSyncComplete()) ?? false
                }
                return await read.value
            },
            sendRequest: request,
            updates: { progress.updates() },
            onCompleted: { [weak privacy] in
                privacy?.reload()
                if let stored = try? UsernamePreferenceStore(database: launchDatabase).loadUsername() {
                    privacy?.setUsername(stored)
                }
                // MSGR-32.14-IOS: the phone's history may land only now that the initial state has.
                history?.initialStateCompleted()
            }
        )
    }

    /// Sends the snapshot request over a shell-built `MessageSender` on the ONE shared database. A failure is simply
    /// not an answer: the model's timer asks again.
    func makeSnapshotRequester(credential: DeviceCredential) -> @Sendable () async -> Void {
        let launchDatabase = database
        let keychain = keychain
        let preferences = preferences
        let profiles = profiles
        let client = snapshotRequestClient ?? MsgrClient(baseURL: baseURL, credential: credential)
        let transport = attachmentTransport
        let attachmentStore = attachmentStore
        let files = attachmentFiles
        return {
            guard let database = try? launchDatabase.database() else { return }
            let sender = MessageSender(
                store: MsgrSignalProtocolStore(database: database, keychain: keychain),
                messages: MessageStore(database: database, attachmentFiles: files),
                client: client,
                preferences: { preferences.current() },
                localProfileKey: { profiles.localProfileKey(for: credential) },
                transport: transport,
                attachmentStore: attachmentStore
            )
            try? await sender.sendSnapshotRequest(timestamp: Int64(Date().timeIntervalSince1970 * 1000))
        }
    }
}
