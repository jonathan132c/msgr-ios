import Foundation
import MsgrAPI
import MsgrCore
import MsgrStorage

/// Uploads one sealed archive part and returns the relay's id for it (the live one: the attachment object-store routes,
/// `POST /attachments/upload-url` + the presigned PUT — the relay sees only ciphertext).
public protocol HistoryArchiveUploading: Sendable {
    func upload(fileAt url: URL, size: Int64) async throws -> String
}

/// Relays a sealed decision envelope to the new device (the live one: `PUT /provisioning/{address}` at the link
/// session's address).
public protocol HistoryKeyDelivering: Sendable {
    func deliver(_ body: ProvisioningEnvelopeBody) async throws
}

/// The phone's side of a phone-approved linked-device history transfer (MSGR-7.6-IOS, docs/history-transfer.md).
///
/// `transfer`: the target device must still be one of the account's devices (`isLinked`), else nothing is archived or
/// sent (`recipientUnavailable`); the history is read from the real encrypted stores; the archive is streamed into
/// sealed parts (`HistoryArchiver`, resumable), each part uploaded at most `maxUploadAttempts` times and never twice;
/// the index part names them all; `isLinked` is read AGAIN (an unlink during the upload leaves the device without a
/// key, `recipientUnavailable`); only then is the session's one-time key consumed, sealed into the decision envelope
/// for the link-session public key and relayed. A failure at any step leaves the new device without a key — no
/// half-approved transfer — and a failure after the key was consumed cannot be retried with it (a new transfer needs
/// a new approval and key). `startFresh` relays a decision without any archive or key. Nothing here logs.
public struct HistoryTransfer: Sendable {
    let messages: MessageStore
    let attachments: EncryptedAttachmentStore
    let uploader: any HistoryArchiveUploading
    let delivery: any HistoryKeyDelivering
    let isLinked: @Sendable (Int) async throws -> Bool
    let workDirectory: @Sendable (String) -> URL
    let seal: @Sendable (Data, Data) throws -> ProvisioningEnvelopeBody

    /// `workDirectory` maps an archive id to the directory its sealed parts are written to (ciphertext only).
    public init(
        messages: MessageStore,
        attachments: EncryptedAttachmentStore,
        uploader: any HistoryArchiveUploading,
        delivery: any HistoryKeyDelivering,
        isLinked: @escaping @Sendable (Int) async throws -> Bool,
        workDirectory: @escaping @Sendable (String) -> URL,
        seal: @escaping @Sendable (Data, Data) throws -> ProvisioningEnvelopeBody = { plaintext, key in
            try HistoryTransferEnvelope.seal(plaintext, to: key)
        }
    ) {
        self.messages = messages
        self.attachments = attachments
        self.uploader = uploader
        self.delivery = delivery
        self.isLinked = isLinked
        self.workDirectory = workDirectory
        self.seal = seal
    }

    /// Transfers `session`'s history to the device whose link-session public key is `newDevicePublicKey`. Calling it
    /// again after a failure before the key was consumed resumes (no part is written or uploaded twice); once the key
    /// is consumed the work directory is deleted whatever happens next, since nothing can resume under that key.
    public func transfer(
        _ session: HistoryTransferSession,
        to newDevicePublicKey: Data
    ) async throws(HistoryTransferFailure) {
        try session.ensureFresh()
        try await requireLinked(session.binding.deviceId)
        let directory = workDirectory(session.archiveId)
        let export: HistoryExport
        do {
            export = try messages.historyExport(
                mediaCutoff: HistoryTransferRules.mediaCutoff(linkSessionStart: session.createdAt)
            )
        } catch {
            throw .archiveFailed
        }
        let parts: [HistoryArchivePart]
        do {
            parts = try HistoryArchiver.write(export, session: session, attachments: attachments, to: directory)
        } catch let failure as HistoryTransferFailure {
            throw failure
        } catch {
            throw .archiveFailed
        }
        var uploaded: [HistoryArchiveIndex.Part] = []
        for part in parts {
            try await uploaded.append(upload(part, session: session))
        }
        let indexPart: HistoryArchivePart
        do {
            indexPart = try HistoryArchiver.writeIndex(
                HistoryArchiveIndex(archiveId: session.archiveId, parts: uploaded),
                session: session,
                to: directory
            )
        } catch let failure as HistoryTransferFailure {
            throw failure
        } catch {
            throw .archiveFailed
        }
        let index = try await upload(indexPart, session: session)
        // The owner may have unlinked the device while the archive went up: re-read `GET /devices` right before the
        // one-time key is consumed and relayed, so a device that is no longer linked gets nothing.
        try await requireLinked(session.binding.deviceId)
        // From here the session's key is spent (or already was): no failure below can be resumed, so the sealed parts
        // are deleted on every exit, success or not.
        defer { try? FileManager.default.removeItem(at: directory) }
        try session.consume()
        let plaintext = HistoryTransferEnvelope.Plaintext(
            binding: session.binding,
            archive: HistoryTransferEnvelope.Archive(
                archiveId: session.archiveId,
                archiveKey: session.archiveKey,
                indexAttachmentId: index.attachmentId,
                indexDigest: index.digest,
                expiresAt: HistoryTransferRules.expiresAt(createdAt: session.createdAt)
            )
        )
        try await deliver(plaintext, to: newDevicePublicKey)
    }

    /// Start fresh: relays a decision that carries no archive and no key. Still only to a device that is linked.
    public func startFresh(
        _ binding: HistoryTransferEnvelope.Binding,
        to newDevicePublicKey: Data
    ) async throws(HistoryTransferFailure) {
        try await requireLinked(binding.deviceId)
        try await deliver(HistoryTransferEnvelope.Plaintext(startFreshFor: binding), to: newDevicePublicKey)
    }

    // MARK: - Steps

    private func requireLinked(_ deviceId: Int) async throws(HistoryTransferFailure) {
        let linked: Bool
        do {
            linked = try await isLinked(deviceId)
        } catch {
            throw .recipientUnavailable
        }
        guard linked, deviceId != LinkedDeviceRules.primaryDeviceId else { throw .recipientUnavailable }
    }

    /// Uploads `part` unless this session already did; at most `maxUploadAttempts` tries.
    private func upload(
        _ part: HistoryArchivePart,
        session: HistoryTransferSession
    ) async throws(HistoryTransferFailure) -> HistoryArchiveIndex.Part {
        if let done = session.uploaded(part.index), done.digest == part.digest {
            return done
        }
        for _ in 0 ..< HistoryTransferRules.maxUploadAttempts {
            if let id = try? await uploader.upload(fileAt: part.url, size: part.size) {
                let record = HistoryArchiveIndex.Part(
                    index: part.index,
                    attachmentId: id,
                    size: part.size,
                    digest: part.digest
                )
                session.recordUpload(record)
                return record
            }
        }
        throw .uploadFailed
    }

    private func deliver(
        _ plaintext: HistoryTransferEnvelope.Plaintext,
        to newDevicePublicKey: Data
    ) async throws(HistoryTransferFailure) {
        do {
            try await delivery.deliver(seal(plaintext.encoded(), newDevicePublicKey))
        } catch {
            throw .deliveryFailed
        }
    }
}

/// The primary device's id (this phone): never a history recipient.
enum LinkedDeviceRules {
    static let primaryDeviceId = 1
}
