import Foundation
import MsgrAPI
import MsgrCore
import MsgrProtocol
import MsgrSecurity
import MsgrSettingsFeature
import MsgrStorage

/// Builds one secure-backup setup flow (MSGR-9.3-IOS) per push of the Secure backups row.
typealias SecureBackupsFactory = @MainActor () -> BackupSetupModel

/// Secure-backup enrollment (MSGR-9.3-IOS) over MsgrProtocol's `BackupEnroller`: derive the keys from the confirmed
/// recovery key, `PUT /backups/auth` (no device credential — a backup belongs to the recovery key, not the account),
/// activate the tier, write derived keys only after both requests succeed, then store intent, confirmed tier and
/// `pendingFirstBackup` on the encrypted preferences row. If that last write fails the three Keychain items are
/// deleted again, so a setup that reports failure leaves nothing that reads as enabled. The Settings feature sees only
/// the recovery key it showed and a payload-free error; this shell never touches a derived key.
struct LiveBackupEnrolling: BackupEnrolling {
    let database: LaunchDatabase
    let keychain: any KeychainStoring
    let client: MsgrClient

    func enroll(_ key: RecoveryKey, tier: BackupTier) async throws(BackupEnrollError) {
        let preferences: PreferencesStore
        do {
            preferences = try PreferencesStore(database: database.database())
        } catch {
            throw .failed
        }
        do throws(BackupEnrollmentFailure) {
            try await BackupEnroller(client: client, keychain: keychain).enroll(key, tier: tier) { granted in
                try preferences.writeBackupSetup(StoredBackupSetup(
                    state: .pendingFirstBackup, tierIntent: tier, activeTier: granted
                ))
            }
        } catch {
            throw .failed
        }
        await BackupSetupModel.configurationChanged()
    }
}

/// Configured-tier activation uses enrollment's serialization without replacing the stored recovery material.
struct LiveBackupTierChanging: BackupTierChanging {
    let database: LaunchDatabase
    let keychain: any KeychainStoring
    let client: MsgrClient

    func changeTier(to tier: BackupTier) async throws(BackupEnrollError) -> BackupTier {
        do {
            let preferences = try PreferencesStore(database: database.database())
            let prior = try preferences.readBackupSetup()
            guard prior.state != .off else { throw BackupEnrollError.failed }
            let granted = try await BackupEnroller(client: client, keychain: keychain).activateTier(tier) { granted in
                let current = try preferences.readBackupSetup()
                guard current.state != .off else { throw BackupEnrollError.failed }
                try preferences.writeBackupSetup(StoredBackupSetup(
                    state: current.state, tierIntent: tier, activeTier: granted
                ))
            }
            await BackupSetupModel.configurationChanged()
            return granted
        } catch { throw .failed }
    }
}

/// Back up now (MSGR-9.4-IOS) over MsgrProtocol's `BackupRunner` on the one shared database, the Keychain's derived
/// backup keys, an UNauthenticated `MsgrClient` (backup routes never carry the device credential) and the process's
/// attachment object transport (the background session on iOS). The runner re-derives the tier from the stored
/// preferences and records success only after the upload answered 2xx; this shell only maps its payload-free failures
/// to the feature's and never touches a key or an archive byte.
struct LiveBackupRunning: BackupRunning {
    let database: LaunchDatabase
    let keychain: any KeychainStoring
    let client: MsgrClient
    let transport: any AttachmentObjectTransport
    let localAci: String
    /// Where each run's protected temp directory is made (and deleted again).
    let workDirectory: URL
    var now: BackupRequestSigner.Clock = BackupRequestSigner.systemClock
    var attachments = EncryptedAttachmentStore()
    var attachmentClient: MsgrClient?

    func lastSuccess() async -> Date? {
        guard let opened = try? database.database(),
              let milliseconds = try? PreferencesStore(database: opened).readBackupLastSuccess()
        else { return nil }
        return Self.date(milliseconds)
    }

    func mediaProgress() async -> BackupMediaProgress? {
        guard let opened = try? database.database(),
              let setup = try? PreferencesStore(database: opened).readBackupSetup(), setup.activeTier == .paid,
              let keys = try? BackupEnroller.storedKeys(in: keychain) else { return nil }
        let store = BackupMediaStore(database: opened)
        var cursor: Int64 = 0
        var required = Set<String>()
        var completed = Set<String>()
        do {
            while true {
                // One read per page: the page carries each row's acknowledgement joined in, as `prepare` reads it.
                let page = try store.eligible(after: cursor, backupID: keys.backupId)
                if page.isEmpty {
                    break
                }
                for row in page {
                    let uuid = row.attachmentID.flatMap { UUID(uuidString: $0)?.uuidString.lowercased() }
                    let id = uuid ?? "missing-\(row.rowID)"
                    required.insert(id)
                    if uuid != nil, row.completion?.plaintextLength == row.size {
                        completed.insert(id)
                    }
                    cursor = row.rowID
                }
            }
        } catch { return nil }
        return BackupMediaProgress(completed: completed.count, required: required.count)
    }

    /// Back up now: the ONE coordinator run (`runCoordinator`, BackupRunWiring.swift) the scheduled task uses too.
    func runBackup() async throws(BackupNowError) -> Date {
        do throws(BackupRunFailure) {
            return try await Self.date(runCoordinator())
        } catch .paidTierNotActive {
            throw .paidTierNotActive
        } catch .tooLarge {
            throw .tooLarge
        } catch .notConfigured, .keysUnavailable {
            throw .notConfigured
        } catch {
            throw .failed
        }
    }

    static func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }

    /// The default run directory parent: a `msgr-backups` folder in the app's temporary directory.
    static var defaultWorkDirectory: URL {
        workDirectory(in: FileManager.default.temporaryDirectory)
    }

    /// The run directory parent under the temporary directory `temporary` (the launch purge sweeps it too).
    static func workDirectory(in temporary: URL) -> URL {
        temporary.appendingPathComponent("msgr-backups", isDirectory: true)
    }
}

extension AppEnvironment {
    #if DEBUG
        /// `-msgr-ui-test-backups ready|fail` (MSGR-9.3-IOS): the setup flow over `PrivacySettingsFixture`'s recovery
        /// key and groups and its scripted backup service — `fail` refuses every enrollment. No server, no Keychain.
        /// MSGR-9.4-IOS adds `backup-now-success|backup-now-fail|backup-now-paid`: the configured screen with Back up
        /// now over `PrivacySettingsFixture.BackupRuns`.
        static let uiTestBackupsArgument = "-msgr-ui-test-backups"

        static func uiTestBackupsFails(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
            uiTestBackupsValue(arguments: arguments) == "fail"
        }

        static func uiTestBackupNowMode(
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> PrivacySettingsFixture.BackupRunMode? {
            uiTestBackupsValue(arguments: arguments).flatMap(PrivacySettingsFixture.BackupRunMode.init(rawValue:))
        }

        /// MSGR-9.7-IOS: `off-success|off-fail|info-on` (`PrivacySettingsFixture.BackupLifecycleMode`).
        static func uiTestBackupLifecycleMode(
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> PrivacySettingsFixture.BackupLifecycleMode? {
            uiTestBackupsValue(arguments: arguments).flatMap(PrivacySettingsFixture.BackupLifecycleMode.init(rawValue:))
        }

        /// The Turn off launch's ONE scripted lifecycle and its configured state (On until a Turn off succeeded),
        /// shared by every setup model the launch builds, like `uiTestBackupRuns`.
        private static let uiTestBackupLifecycle = uiTestBackupLifecycleMode().map {
            PrivacySettingsFixture.BackupLifecycle(fails: $0 == .offFail)
        }

        @MainActor private static var uiTestBackupTurnedOff = false

        @MainActor
        private static func scriptedBackupOff(
            onStateChanged: @escaping @MainActor (BackupState) -> Void
        ) -> BackupSetupModel? {
            guard let lifecycle = uiTestBackupLifecycle, uiTestBackupLifecycleMode() != .infoOn else { return nil }
            return BackupSetupModel(
                enroller: PrivacySettingsFixture.BackupService(),
                pasteboard: recoveryKeyPasteboard(), printer: recoveryKeyPrinter(),
                makeKey: { PrivacySettingsFixture.recoveryKey },
                pickGroups: { PrivacySettingsFixture.confirmationGroups },
                readState: { uiTestBackupTurnedOff ? .unconfigured : .configured(.on) },
                backupOff: BackupOffModel(lifecycle: lifecycle),
                onStateChanged: { state in
                    if state == .off {
                        uiTestBackupTurnedOff = true
                    }
                    onStateChanged(state)
                }
            )
        }

        private static func uiTestBackupsValue(arguments: [String]) -> String? {
            guard let index = arguments.firstIndex(of: uiTestBackupsArgument), arguments.indices.contains(index + 1)
            else { return nil }
            return arguments[index + 1]
        }

        /// The Back up now launch's ONE scripted runner (nil outside such a launch), shared by every setup model the
        /// launch builds as production's runner shares the one store: SwiftUI may run `SecureBackupsScreen`'s init
        /// (and so this factory) again while the screen is up or being popped, and a fresh runner per model would
        /// forget the recorded time.
        private static let uiTestBackupRuns = uiTestBackupNowMode().map {
            PrivacySettingsFixture.BackupRuns(mode: $0)
        }

        /// The Back up now launch's recorded backup state, the fixture's stand-in for the stored preferences row: the
        /// launch starts at Pending first backup and a successful run records On. Every setup model reads it
        /// (`readState`) and writes what it reports, so a model built after the upload reads On — never the starting
        /// Pending first backup it would otherwise push back onto the Privacy row.
        @MainActor private static var uiTestBackupState = BackupState.pendingFirstBackup

        /// The UI-test Last backup format: fixed locale and zone, so the row reads the same on every simulator.
        static func uiTestBackupDate(_ date: Date) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "d MMM yyyy, HH:mm"
            return formatter.string(from: date)
        }

        @MainActor
        private static func scriptedBackupSetup(
            onStateChanged: @escaping @MainActor (BackupState) -> Void
        ) -> BackupSetupModel? {
            guard UITestLaunchMode.isActive(), !UITestBackupPaidFixture.isActive else { return nil }
            if let off = scriptedBackupOff(onStateChanged: onStateChanged) {
                return off
            }
            if let runs = uiTestBackupRuns {
                return BackupSetupModel(
                    enroller: PrivacySettingsFixture.BackupService(),
                    pasteboard: recoveryKeyPasteboard(), printer: recoveryKeyPrinter(),
                    readState: { .configured(uiTestBackupState) },
                    backupNow: BackupNowModel(runner: runs, formatDate: { uiTestBackupDate($0) }),
                    onStateChanged: { state in
                        uiTestBackupState = state
                        onStateChanged(state)
                    }
                )
            }
            return BackupSetupModel(
                enroller: PrivacySettingsFixture.BackupService(fails: uiTestBackupsFails()),
                pasteboard: recoveryKeyPasteboard(), printer: recoveryKeyPrinter(),
                makeKey: { PrivacySettingsFixture.recoveryKey },
                pickGroups: { PrivacySettingsFixture.confirmationGroups },
                onStateChanged: onStateChanged
            )
        }
    #endif

    /// Back up now's model for `localAci`'s account (MSGR-9.4-IOS) over `LiveBackupRunning`.
    @MainActor
    func makeBackupNow(
        localAci: String, credential: DeviceCredential? = nil, backupClient: MsgrClient? = nil
    ) -> BackupNowModel {
        BackupNowModel(
            runner: makeBackupRunning(localAci: localAci, credential: credential, backupClient: backupClient)
        )
    }

    /// The stored secure-backup state for the Privacy row: Off when the store cannot be read (never On), and Off when
    /// the Keychain no longer holds the derived keys the state depends on (a restored database without its
    /// ThisDeviceOnly items cannot back anything up).
    func storedBackupState() -> BackupState {
        Self.storedBackupState(database: database, keychain: keychain)
    }

    static func storedBackupState(database: LaunchDatabase, keychain: any KeychainStoring) -> BackupState {
        guard let state = try? PreferencesStore(database: database.database()).readBackupSetup().state,
              state != .off,
              (try? BackupEnroller.storedKeys(in: keychain)) != nil
        else { return .off }
        return state
    }

    /// Positive setup authority, separate from the Privacy row's conservative display fallback.
    func backupSetupAvailability() -> BackupSetupAvailability {
        guard let opened = try? database.database(),
              let state = try? PreferencesStore(database: opened).readBackupSetup().state
        else {
            return .unavailable
        }
        var keyState = BackupEnroller.setupKeyState(in: keychain)
        if state == .off, keyState == .configured || keyState == .unavailable {
            // MSGR-9.7-IOS: a Turn off whose Keychain cleanup stopped after Off was stored left derived keys behind and
            // the Turn off button is gone; finish the cleanup here so setup is not stuck on them.
            BackupDisabler.finishInterruptedCleanup(database: opened, keychain: keychain)
            keyState = BackupEnroller.setupKeyState(in: keychain)
        }
        switch keyState {
        case .empty: return state == .off ? .unconfigured : .unavailable
        case .pending: return state == .on ? .unavailable : .unconfigured
        case .configured: return state == .off ? .unavailable : .configured(state)
        case .unavailable: return .unavailable
        }
    }

    /// Secure-backup setup's model (MSGR-9.3-IOS): enrollment through `LiveBackupEnrolling` over an UNauthenticated
    /// `MsgrClient` and the real Keychain, Copy through the local-only 60 s pasteboard, Print through the system print
    /// panel, and success reported to `privacy`'s Secure backups row as `.pendingFirstBackup`. A DEBUG UI-test launch
    /// shows the fixture key and asks for the fixture's groups, and never reaches a server or the Keychain.
    /// MSGR-9.4-IOS: with the registered `localAci` the configured screen offers Back up now (`makeBackupNow`); a
    /// Back up now UI-test launch shows the configured screen over the scripted runs.
    @MainActor
    func makeBackupSetup(
        privacy: PrivacySettingsModel,
        localAci: String? = nil,
        credential: DeviceCredential? = nil,
        backupClient: MsgrClient? = nil
    ) -> BackupSetupModel {
        let onStateChanged: @MainActor (BackupState) -> Void = { [weak privacy] state in
            privacy?.setBackupState(state)
        }
        #if DEBUG
            if let scripted = Self.scriptedBackupSetup(onStateChanged: onStateChanged) {
                return scripted
            }
        #endif
        return BackupSetupModel(
            enroller: LiveBackupEnrolling(
                database: database, keychain: keychain,
                client: backupClient ?? backupAPI ?? MsgrClient(baseURL: baseURL)
            ),
            pasteboard: Self.recoveryKeyPasteboard(),
            printer: Self.recoveryKeyPrinter(),
            makeKey: Self.backupRecoveryKey,
            pickGroups: Self.backupConfirmationGroups,
            readState: { backupSetupAvailability() },
            backupNow: localAci.map {
                makeBackupNow(localAci: $0, credential: credential, backupClient: backupClient)
            },
            tierChanging: LiveBackupTierChanging(
                database: database, keychain: keychain,
                client: backupClient ?? backupAPI ?? MsgrClient(baseURL: baseURL)
            ),
            readActiveTier: { try? PreferencesStore(database: database.database()).readBackupSetup().activeTier },
            readTierIntent: { try? PreferencesStore(database: database.database()).readBackupSetup().tierIntent },
            backupOff: makeBackupOff(backupClient: backupClient),
            onStateChanged: onStateChanged
        )
    }

    private static func backupRecoveryKey() throws -> RecoveryKey {
        #if DEBUG
            if UITestBackupPaidFixture.isActive {
                return PrivacySettingsFixture.recoveryKey
            }
        #endif
        return try RecoveryKey.generate()
    }

    @MainActor
    private static func backupConfirmationGroups() -> [Int] {
        #if DEBUG
            if UITestBackupPaidFixture.isActive {
                return PrivacySettingsFixture.confirmationGroups
            }
        #endif
        return BackupSetupModel.randomGroups()
    }

    private static func recoveryKeyPasteboard() -> any RecoveryKeyPasteboard {
        #if canImport(UIKit)
            SystemRecoveryKeyPasteboard()
        #else
            NoRecoveryKeyPasteboard()
        #endif
    }

    private static func recoveryKeyPrinter() -> any RecoveryKeyPrinting {
        #if os(iOS)
            SystemRecoveryKeyPrinter()
        #else
            NoRecoveryKeyPrinter()
        #endif
    }
}

#if !canImport(UIKit)
    /// Where there is no UIPasteboard (macOS `swift build`) Copy does nothing: the key never reaches a pasteboard
    /// without the expiry and local-only options.
    private struct NoRecoveryKeyPasteboard: RecoveryKeyPasteboard {
        func copy(_: String, expiresAfter _: TimeInterval, localOnly _: Bool) {}
    }
#endif
