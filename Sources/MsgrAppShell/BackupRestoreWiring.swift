import Foundation
import MsgrAPI
import MsgrCore
import MsgrProtocol
import MsgrStorage

/// The registration Restore from backup step's service (MSGR-9.6-IOS): imports the backup `key` opens and returns the
/// media pass to run once registration continued (nil when there is nothing to fetch).
protocol BackupRestoring: Sendable {
    func restore(_ key: RecoveryKey) async throws(BackupRestoreFailure) -> BackupMediaRestore?
}

/// The production restore over MsgrProtocol's `BackupRestorer`: the one shared database, an UNauthenticated
/// `MsgrClient` for the signed backup routes (a fresh install restores the recovery key's backup, never an account's),
/// the process's attachment object transport for the presigned GETs, the encrypted attachment store, and — for the free
/// tier's relay pointers only — the newly registered device's credential. `localAci` is that credential's aci, so the
/// archive's own messages are restored as outgoing. `claims` are the process's ONE attachment download claims
/// (`AppEnvironment.attachmentDownloads`), so the shell's downloader skips the pointers the media pass reserved.
/// Nothing here touches the Keychain, a session or a prekey.
struct LiveBackupRestoring: BackupRestoring {
    let database: LaunchDatabase
    let client: MsgrClient
    let transport: any AttachmentObjectTransport
    let attachments: EncryptedAttachmentStore
    let relayClient: MsgrClient?
    let localAci: String
    let workDirectory: URL
    let claims: AttachmentDownloadClaims

    func restore(_ key: RecoveryKey) async throws(BackupRestoreFailure) -> BackupMediaRestore? {
        let opened: MsgrDatabase
        do {
            opened = try database.database()
        } catch {
            throw .storeUnavailable
        }
        let outcome = try await BackupRestorer(
            database: opened, client: client, transport: transport, attachments: attachments,
            relayClient: relayClient, workDirectory: workDirectory, claims: claims
        ).restore(recoveryKey: key, localAci: localAci)
        guard outcome.pointers > 0 else {
            outcome.media.releaseReservation()
            return nil
        }
        return outcome.media
    }
}

extension AppEnvironment {
    /// The production restore for the account `credential` just registered.
    func makeBackupRestoring(credential: DeviceCredential, backupClient: MsgrClient? = nil) -> any BackupRestoring {
        LiveBackupRestoring(
            database: database,
            client: backupClient ?? backupAPI ?? MsgrClient(baseURL: baseURL),
            transport: attachmentTransport,
            attachments: attachmentStore,
            relayClient: MsgrClient(baseURL: baseURL, credential: credential),
            localAci: credential.aci,
            workDirectory: LiveBackupRunning.defaultWorkDirectory,
            claims: attachmentDownloads
        )
    }

    /// The registration Restore from backup step for `credential`; `onFinished` continues registration (the shell
    /// installs its services, and `makePreKeySetup` makes this device's protocol material new). A DEBUG
    /// `-msgr-ui-test-backups restore-success|restore-wrong-key` launch restores through a scripted service instead.
    @MainActor
    func makeRegistrationRestore(
        credential: DeviceCredential,
        onFinished: @escaping @MainActor (DeviceCredential) -> Void
    ) -> RegistrationRestoreModel {
        #if DEBUG
            if let mode = Self.uiTestRestoreMode() {
                return RegistrationRestoreModel(
                    credential: credential, restoring: UITestRestoring(mode: mode), onFinished: onFinished
                )
            }
        #endif
        return RegistrationRestoreModel(
            credential: credential, restoring: makeBackupRestoring(credential: credential), onFinished: onFinished
        )
    }

    #if DEBUG
        /// `-msgr-ui-test-backups restore-success|restore-wrong-key` (MSGR-9.6-IOS).
        enum UITestRestoreMode: String {
            case success = "restore-success"
            case wrongKey = "restore-wrong-key"
        }

        static func uiTestRestoreMode(
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> UITestRestoreMode? {
            guard UITestLaunchMode.isActive(arguments: arguments),
                  let index = arguments.firstIndex(of: uiTestBackupsArgument), arguments.indices.contains(index + 1)
            else { return nil }
            return UITestRestoreMode(rawValue: arguments[index + 1])
        }

        /// The account a restore UI-test launch registers as.
        static let uiTestRestoreCredential = DeviceCredential(
            aci: "00000000-0000-4000-8000-000000000001", deviceId: 1, password: "ui-test"
        )
    #endif
}

#if DEBUG
    /// A restore UI-test launch's scripted service: `restore-success` accepts only the contract's vector key (bytes
    /// 0x00…0x27, `aaas ea2e …`), `restore-wrong-key` refuses every key as the first chunk would. No network, no store.
    struct UITestRestoring: BackupRestoring {
        let mode: AppEnvironment.UITestRestoreMode

        func restore(_ key: RecoveryKey) async throws(BackupRestoreFailure) -> BackupMediaRestore? {
            guard mode == .success, key.value == Data((0 ..< 40).map(UInt8.init)) else { throw .wrongKey }
            return nil
        }
    }
#endif
