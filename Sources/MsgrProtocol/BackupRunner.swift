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

/// The production backup coordinator (MSGR-9.4-IOS archive owner, MSGR-9.5-IOS paid-provider registration).
///
/// One `run()`: re-derive the tier from the stored preferences (never trusted from a caller), read the derived keys
/// from the Keychain (`BackupEnroller.storedKeys`), write the archive (`BackupArchiveWriter` → gzip → nonce-prefixed
/// chunked AEAD) into a protected file in a fresh run directory under `workDirectory`, refuse it above the free tier's
/// cap BEFORE any request, then `POST /backups/upload-url` (signed with the X-Backup-* headers, never the device
/// credential) and PUT the file through the attachment object transport (the iOS background session in production).
///
/// Invariants:
/// - An unactivated intent or a confirmed paid tier without its provider refuses before anything is built or sent.
/// - The free tier uploads the archive only: one upload-url request and one PUT, never a media upload.
/// - Success (`backup_state` On + `backup_last_success_at`) is recorded ONLY after the PUT answered 2xx; any failure
///   leaves both as they were.
/// - The run directory and everything in it are deleted on every exit, success or failure; a run also sweeps any
///   `backup-*` directory a killed earlier run left behind.
/// - One run at a time per process (`.busy`). Nothing here logs.
/// - MSGR-9.7-IOS: every run is registered on `BackupRunGate`; Turn off's `stop()` cancels it and waits for it to end,
///   and a stopped run never sends another request or records success.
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
    private let paidProvider: BackupPaidMediaProvider?
    /// The stop switch Turn off uses (MSGR-9.7-IOS); production shares `BackupRunGate.shared`.
    let gate: BackupRunGate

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
        measuredSize: @escaping @Sendable (Int64) -> Int64 = { $0 },
        paidProvider: BackupPaidMediaProvider? = nil,
        gate: BackupRunGate = .shared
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
        self.paidProvider = paidProvider
        self.gate = gate
    }

    /// Runs the confirmed provider's backup; returns success only after required media and archive acknowledgements.
    /// MSGR-9.7-IOS: the whole run is registered on `gate`, so Turn off can cancel it and wait for it to settle; a
    /// stopped gate refuses the run (`.busy`), and a stop mid-run ends it before the upload-url request or the PUT
    /// (`.uploadFailed`) or, once the PUT answered, before success is recorded (`.recordFailed`). MSGR-11.169-IOS: a
    /// stop or cancel during the archive build ends it at the next page boundary, also as `.uploadFailed`.
    @discardableResult
    public func run() async throws(BackupRunFailure) -> Int64 {
        try await gated { () async throws(BackupRunFailure) -> Int64 in try await runOwned() }
    }

    private func runOwned() async throws(BackupRunFailure) -> Int64 {
        guard Self.running.acquire() else { throw .busy }
        defer { Self.running.release() }
        guard BackupOperationOwnership.acquire() else { throw .busy }
        defer { BackupOperationOwnership.release() }
        let preferences = PreferencesStore(database: database)
        let tier = try checkTier(preferences)
        let keys = try storedKeys()
        sweepAbandonedRuns()
        let runDirectory = workDirectory.appendingPathComponent("backup-\(UUID().uuidString.lowercased())")
        defer { try? FileManager.default.removeItem(at: runDirectory) }
        let archive = runDirectory.appendingPathComponent("archive", isDirectory: false)
        if tier == .paid, let paidProvider {
            try checkpoint(.uploadFailed)
            do { try await paidProvider.prepare(keys: keys, directory: runDirectory) } catch { throw .uploadFailed }
        }
        let size = try build(keys: keys, tier: tier, to: archive)
        if tier == .free, measuredSize(size) > Self.freeTierLimit {
            throw .tooLarge
        }
        try await upload(archive, size: size, tier: tier, keys: keys)
        // A run stopped while its PUT was on the wire never reports On: Turn off deletes what it uploaded.
        try checkpoint(.recordFailed)
        let completedAt = now()
        do {
            try preferences.recordBackupSuccess(at: completedAt)
        } catch {
            throw .recordFailed
        }
        return completedAt
    }

    /// The derived keys `BackupEnroller` stored; an unreadable or missing item is `.keysUnavailable`.
    private func storedKeys() throws(BackupRunFailure) -> BackupKeys {
        let stored: BackupKeys?
        do {
            stored = try BackupEnroller.storedKeys(in: keychain)
        } catch {
            throw .keysUnavailable
        }
        guard let keys = stored else { throw .keysUnavailable }
        return keys
    }

    /// One signed upload-url request and one PUT of the sealed archive. A 413 is the free tier's size refusal;
    /// for paid it is an ordinary upload failure (the 100 MiB device refusal is free-tier only).
    private func upload(
        _ archive: URL, size: Int64, tier: BackupTier, keys: BackupKeys
    ) async throws(BackupRunFailure) {
        try checkpoint(.uploadFailed)
        let target: BackupUploadTarget
        do throws(MsgrAPIError) {
            target = try await client.requestBackupUpload(
                contentLength: size,
                signer: BackupRequestSigner(keys: keys, now: now)
            )
        } catch .http(status: 413, body: _) {
            throw tier == .free ? .tooLarge : .uploadFailed
        } catch {
            throw .uploadFailed
        }
        try checkpoint(.uploadFailed)
        do {
            try await transport.put(fileAt: archive, to: target.url, headers: target.headers)
        } catch {
            throw .uploadFailed
        }
    }

    /// The confirmed provider re-derived from preferences. An unactivated paid intent never substitutes a free run.
    private func checkTier(_ preferences: PreferencesStore) throws(BackupRunFailure) -> BackupTier {
        let setup: StoredBackupSetup
        do {
            setup = try preferences.readBackupSetup()
        } catch {
            throw .storeUnavailable
        }
        guard setup.state != .off, setup.tierIntent != nil else { throw .notConfigured }
        guard let tier = setup.activeTier else { throw .paidTierNotActive }
        switch tier {
        case .free: return .free
        case .paid:
            guard paidProvider != nil else { throw .paidTierNotActive }
            return .paid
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

    private func build(keys: BackupKeys, tier: BackupTier, to archive: URL) throws(BackupRunFailure) -> Int64 {
        let resolver: BackupArchiveWriter.AttachmentResolver? = if tier == .paid, let paidProvider {
            { try paidProvider.pointers(messageIDs: $0, keys: keys) }
        } else {
            nil
        }
        do throws(BackupArchiveError) {
            return try BackupArchive.build(
                writer: BackupArchiveWriter(
                    store: MessageStore(database: database), localAci: localAci, attachmentResolver: resolver,
                    shouldContinue: { [gate] in !gate.isStopped && !Task.isCancelled }
                ),
                createdAt: now(),
                tier: tier,
                sealing: BackupArchive.Sealing(archiveKey: keys.archiveKey, nonce: makeNonce()),
                to: archive
            )
        } catch .storeUnreadable {
            throw .storeUnavailable
        } catch .cancelled {
            // The failure the upload checkpoint gives a stopped run, reached without waiting out the build.
            throw .uploadFailed
        } catch {
            throw .archiveFailed
        }
    }
}
