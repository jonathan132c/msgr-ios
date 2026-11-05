import Foundation
import MsgrAPI
import MsgrCore
import MsgrSecurity
import MsgrStorage

/// Why a backup run did not upload. Payload-free: no case carries a key, a URL or a server body.
public enum BackupRunFailure: Error, Equatable, Sendable {
    /// Secure backups are not set up on this device (state Off, or no tier chosen).
    case notConfigured
    /// The paid tier is selected but no paid provider is installed (MSGR-9.5-IOS): nothing is built or sent, and no
    /// free archive is uploaded in its place.
    case paidTierNotActive
    /// The Keychain holds no complete set of derived backup keys (or could not be read).
    case keysUnavailable
    /// The encrypted store could not be read.
    case storeUnavailable
    /// The archive could not be compressed or sealed.
    case archiveFailed
    /// The sealed archive is above the free tier's 100 MiB: refused before any request.
    case tooLarge
    /// The upload URL request or the upload itself failed.
    case uploadFailed
    /// The upload finished but its success could not be recorded (the backup may have been turned off meanwhile).
    case recordFailed
    /// Another backup run is in progress.
    case busy
}

/// The production free-tier backup coordinator (MSGR-9.4-IOS, docs/secure-backups.md "Upload").
///
/// One `run()`: re-derive the tier from the stored preferences (never trusted from a caller), read the derived keys
/// from the Keychain (`BackupEnroller.storedKeys`), write the archive (`BackupArchiveWriter` → gzip → nonce-prefixed
/// chunked AEAD) into a protected file in a fresh run directory under `workDirectory`, refuse it above the free tier's
/// cap BEFORE any request, then `POST /backups/upload-url` (signed with the X-Backup-* headers, never the device
/// credential) and PUT the file through the attachment object transport (the iOS background session in production).
///
/// Invariants:
/// - A paid tier intent with no paid provider refuses `.paidTierNotActive` before anything is built or sent.
/// - The free tier uploads the archive only: one upload-url request and one PUT, never a media upload.
/// - Success (`backup_state` On + `backup_last_success_at`) is recorded ONLY after the PUT answered 2xx; any failure
///   leaves both as they were.
/// - The run directory and everything in it are deleted on every exit, success or failure; a run also sweeps any
///   `backup-*` directory a killed earlier run left behind.
/// - One run at a time per process (`.busy`). Nothing here logs.
public struct BackupRunner: Sendable {
    /// The free tier's largest sealed archive (the server's free cap): 100 MiB.
    public static let freeTierLimit: Int64 = AttachmentLimits.maxCiphertextBytes

    private static let running = RunOwnership()

    private final class RunOwnership: @unchecked Sendable {
        private let lock = NSLock()
        private var active = false

        func acquire() -> Bool {
            lock.withLock {
                guard !active else { return false }
                active = true
                return true
            }
        }

        func release() {
            lock.withLock { active = false }
        }
    }

    private let database: MsgrDatabase
    private let keychain: any KeychainStoring
    private let client: MsgrClient
    private let transport: any AttachmentObjectTransport
    private let localAci: String
    private let workDirectory: URL
    private let now: BackupRequestSigner.Clock
    private let makeNonce: @Sendable () -> Data
    private let measuredSize: @Sendable (Int64) -> Int64

    /// `client` needs no credential (backup routes never carry one). `workDirectory` holds each run's protected temp
    /// directory. `now` is the ms clock for the archive header, the request signatures and the recorded success;
    /// `makeNonce` the archive's base nonce; `measuredSize` maps the sealed length to the length the cap is checked
    /// against (identity in production; a test uses it to stand in for a > 100 MiB archive without writing one).
    public init(
        database: MsgrDatabase,
        keychain: any KeychainStoring,
        client: MsgrClient,
        transport: any AttachmentObjectTransport,
        localAci: String,
        workDirectory: URL,
        now: @escaping BackupRequestSigner.Clock = BackupRequestSigner.systemClock,
        makeNonce: @escaping @Sendable () -> Data = { AttachmentCipher.generateNonce() },
        measuredSize: @escaping @Sendable (Int64) -> Int64 = { $0 }
    ) {
        self.database = database
        self.keychain = keychain
        self.client = client
        self.transport = transport
        self.localAci = localAci
        self.workDirectory = workDirectory
        self.now = now
        self.makeNonce = makeNonce
        self.measuredSize = measuredSize
    }

    /// Runs one free-tier backup; returns the recorded success time (ms).
    @discardableResult
    public func run() async throws(BackupRunFailure) -> Int64 {
        guard Self.running.acquire() else { throw .busy }
        defer { Self.running.release() }
        let preferences = PreferencesStore(database: database)
        try checkTier(preferences)
        let stored: BackupKeys?
        do {
            stored = try BackupEnroller.storedKeys(in: keychain)
        } catch {
            throw .keysUnavailable
        }
        guard let keys = stored else { throw .keysUnavailable }
        sweepAbandonedRuns()
        let runDirectory = workDirectory.appendingPathComponent("backup-\(UUID().uuidString.lowercased())")
        defer { try? FileManager.default.removeItem(at: runDirectory) }
        let archive = runDirectory.appendingPathComponent("archive", isDirectory: false)
        let size = try build(keys: keys, to: archive)
        guard measuredSize(size) <= Self.freeTierLimit else { throw .tooLarge }
        let target: BackupUploadTarget
        do throws(MsgrAPIError) {
            target = try await client.requestBackupUpload(
                contentLength: size,
                signer: BackupRequestSigner(keys: keys, now: now)
            )
        } catch .http(status: 413, body: _) {
            throw .tooLarge
        } catch {
            throw .uploadFailed
        }
        do {
            try await transport.put(fileAt: archive, to: target.url, headers: target.headers)
        } catch {
            throw .uploadFailed
        }
        let completedAt = now()
        do {
            try preferences.recordBackupSuccess(at: completedAt)
        } catch {
            throw .recordFailed
        }
        return completedAt
    }

    /// The tier re-derived from the stored preferences: Off or no tier is `.notConfigured`, paid `.paidTierNotActive`.
    private func checkTier(_ preferences: PreferencesStore) throws(BackupRunFailure) {
        let setup: StoredBackupSetup
        do {
            setup = try preferences.readBackupSetup()
        } catch {
            throw .storeUnavailable
        }
        guard setup.state != .off, let tier = setup.tierIntent else { throw .notConfigured }
        switch tier {
        case .free: return
        case .paid: throw .paidTierNotActive
        }
    }

    /// Deletes every `backup-*` run directory a killed or jetsammed earlier run left behind (its `defer` never ran).
    /// Called while this process holds the one-run ownership, so no live run's directory is ever removed.
    private func sweepAbandonedRuns() {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: workDirectory,
            includingPropertiesForKeys: nil
        ) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix("backup-") {
            try? manager.removeItem(at: entry)
        }
    }

    private func build(keys: BackupKeys, to archive: URL) throws(BackupRunFailure) -> Int64 {
        do throws(BackupArchiveError) {
            return try BackupArchive.build(
                writer: BackupArchiveWriter(store: MessageStore(database: database), localAci: localAci),
                createdAt: now(),
                tier: .free,
                sealing: BackupArchive.Sealing(archiveKey: keys.archiveKey, nonce: makeNonce()),
                to: archive
            )
        } catch .storeUnreadable {
            throw .storeUnavailable
        } catch {
            throw .archiveFailed
        }
    }
}
