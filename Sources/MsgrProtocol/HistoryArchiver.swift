import CryptoKit
import Foundation
import LibSignalClient
import MsgrCore
import MsgrStorage

/// Why a history transfer did not complete. Payload-free: no case carries a key, a byte, an id or an address.
public enum HistoryTransferFailure: Error, Equatable, Sendable {
    /// This session's one-time archive key was already used: a second archive or decision under it is refused.
    case keyConsumed
    /// The target device is no longer one of the account's devices (unlinked, revoked, never linked).
    case recipientUnavailable
    /// The phone's stores could not be read or the archive could not be written.
    case archiveFailed
    /// The phone's history changed under an interrupted archive (a frozen entry is gone): start a new transfer.
    case sourceChanged
    /// A part could not be uploaded after `HistoryTransferRules.maxUploadAttempts` tries.
    case uploadFailed
    /// The decision envelope could not be sealed or relayed.
    case deliveryFailed
}

/// One approved transfer (MSGR-7.6-IOS): its archive id, binding and the FRESH one-time 32-byte archive key, which
/// exists only in memory — never on disk, in the Keychain or a log — and is consumed when the decision envelope that
/// carries it is sealed. After that the session refuses another archive or envelope (`keyConsumed`). Upload progress is
/// remembered here, so a resumed transfer never uploads a part twice.
public final class HistoryTransferSession: @unchecked Sendable {
    public let archiveId: String
    public let binding: HistoryTransferEnvelope.Binding
    /// When the link session was approved (ms-epoch): the 45-day media boundary and the expiry are measured from it.
    public let createdAt: Int64
    let archiveKey: Data

    private let lock = NSLock()
    private var consumed = false
    private var uploads: [UInt32: HistoryArchiveIndex.Part] = [:]

    /// A fresh session: a random archive id and a fresh one-time key (`AttachmentCipher.generateKey`). Tests inject
    /// both for the pinned vector.
    public init(
        binding: HistoryTransferEnvelope.Binding,
        createdAt: Int64,
        archiveId: String = UUID().uuidString.lowercased(),
        archiveKey: Data = AttachmentCipher.generateKey()
    ) {
        self.binding = binding
        self.createdAt = createdAt
        self.archiveId = archiveId
        self.archiveKey = archiveKey
    }

    /// Whether the key was handed out.
    public var isConsumed: Bool {
        lock.withLock { consumed }
    }

    func ensureFresh() throws(HistoryTransferFailure) {
        if isConsumed {
            throw .keyConsumed
        }
    }

    /// Marks the key consumed, exactly once; a second call throws `keyConsumed`.
    func consume() throws(HistoryTransferFailure) {
        let first = lock.withLock {
            defer { consumed = true }
            return !consumed
        }
        guard first else { throw .keyConsumed }
    }

    func uploaded(_ index: UInt32) -> HistoryArchiveIndex.Part? {
        lock.withLock { uploads[index] }
    }

    func recordUpload(_ part: HistoryArchiveIndex.Part) {
        lock.withLock { uploads[part.index] = part }
    }
}

/// One sealed part of an archive on disk.
public struct HistoryArchivePart: Equatable, Sendable {
    public let index: UInt32
    public let url: URL
    public let size: Int64
    public let digest: Data
}

/// Streams a history archive (MSGR-7.6-IOS, docs/history-transfer.md) into a directory of sealed parts.
///
/// - Part 0 is the manifest; part `n` (1 …) is the n-th media file; the index part (`indexPart`) is written last by
///   `writeIndex`, once every other part has its upload id.
/// - Part `i` is sealed with the chunked AEAD of docs/content-schema.md (1 MiB chunks, index || final AAD) under its
///   OWN key, HKDF-SHA256(archiveKey, salt: empty, info: `msgr-history-part` || i as big-endian uint32)
/// (LibSignalClient
///   `hkdf`), with the all-zero base nonce — safe because each part key seals exactly one plaintext — so a swapped,
///   dropped or re-ordered part never opens.
/// - Media is read from the encrypted attachment store chunk by chunk (`AttachmentCipher.open(fileAt:)`) and each
///   verified chunk is re-sealed straight into the part file: NO plaintext temporary file, and the relay only ever
///   receives ciphertext. A part is written to `<i>.sealing` and renamed to `<i>.part` only once complete, so an
///   interrupted run resumes at the first missing part and never writes an entry twice; the manifest frozen in part 0
///   is what a resume continues.
public enum HistoryArchiver {
    /// The index part's key index.
    public static let indexPart = UInt32.max
    public static let partInfo = Data("msgr-history-part".utf8)
    /// Every part's base nonce.
    public static let partNonce = Data(count: AttachmentCipher.nonceSize)

    /// The key of part `index`.
    public static func partKey(archiveKey: Data, index: UInt32) throws -> Data {
        var info = partInfo
        info.append(contentsOf: withUnsafeBytes(of: index.bigEndian) { Data($0) })
        return try hkdf(outputLength: AttachmentCipher.keySize, inputKeyMaterial: archiveKey, salt: Data(), info: info)
    }

    /// Writes (or resumes) parts 0 … n of `session`'s archive of `export` into `directory`. `afterPart` runs after
    /// each part is complete; a throw from it interrupts the run (what a cancelled transfer or a killed stream does).
    public static func write(
        _ export: HistoryExport,
        session: HistoryTransferSession,
        attachments: EncryptedAttachmentStore,
        to directory: URL,
        afterPart: (UInt32) throws -> Void = { _ in }
    ) throws -> [HistoryArchivePart] {
        try session.ensureFresh()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw HistoryTransferFailure.archiveFailed
        }
        let manifest = try frozenManifest(export, session: session, directory: directory)
        var parts = try [sealed(index: 0, directory: directory, session: session) { sealer, output in
            try writeChunks(of: manifest.encoded(), sealer: &sealer, output: output)
        }]
        try afterPart(0)
        let files = Dictionary(export.media.map { (MediaKey($0.messageID, $0.position), $0.localFile) }) { first, _ in
            first
        }
        for media in manifest.media {
            guard let file = files[MediaKey(media.messageId, media.position)] else {
                throw HistoryTransferFailure.sourceChanged
            }
            try parts.append(sealed(index: media.part, directory: directory, session: session) { sealer, output in
                guard let source = attachments.url(for: file.fileID) else { throw HistoryTransferFailure.sourceChanged }
                try AttachmentCipher.open(
                    fileAt: source,
                    key: file.key,
                    nonce: file.nonce
                ) { chunk, last throws(AttachmentCipherError) in
                    try ProtectedFile.write(sealer.seal(chunk, final: last), to: output)
                }
            })
            try afterPart(media.part)
        }
        return parts
    }

    /// Seals the index part (where every part went) into `directory`.
    public static func writeIndex(
        _ index: HistoryArchiveIndex,
        session: HistoryTransferSession,
        to directory: URL
    ) throws -> HistoryArchivePart {
        try session.ensureFresh()
        try? FileManager.default.removeItem(at: url(of: indexPart, in: directory))
        return try sealed(index: indexPart, directory: directory, session: session) { sealer, output in
            try writeChunks(of: index.encoded(), sealer: &sealer, output: output)
        }
    }

    // MARK: - Helpers

    private struct MediaKey: Hashable {
        let messageID: String
        let position: Int

        init(_ messageID: String, _ position: Int) {
            self.messageID = messageID
            self.position = position
        }
    }

    static func url(of index: UInt32, in directory: URL, suffix: String = "part") -> URL {
        directory.appendingPathComponent("\(index).\(suffix)", isDirectory: false)
    }

    /// The manifest of part 0 when an earlier run completed it (a resume continues exactly that list), else a new
    /// one built from `export`.
    private static func frozenManifest(
        _ export: HistoryExport,
        session: HistoryTransferSession,
        directory: URL
    ) throws -> HistoryArchiveManifest {
        let existing = url(of: 0, in: directory)
        if FileManager.default.fileExists(atPath: existing.path) {
            guard let data = try? Data(contentsOf: existing),
                  let key = try? partKey(archiveKey: session.archiveKey, index: 0),
                  let plaintext = try? AttachmentCipher.open(data, key: key, nonce: partNonce),
                  let manifest = HistoryArchiveCodec.decode(HistoryArchiveManifest.self, from: plaintext),
                  manifest.archiveId == session.archiveId
            else { throw HistoryTransferFailure.archiveFailed }
            return manifest
        }
        return manifest(export, session: session)
    }

    static func manifest(_ export: HistoryExport, session: HistoryTransferSession) -> HistoryArchiveManifest {
        HistoryArchiveManifest(
            archiveId: session.archiveId,
            aci: session.binding.aci,
            deviceId: session.binding.deviceId,
            createdAt: session.createdAt,
            mediaCutoff: export.mediaCutoff,
            conversations: export.conversations.map {
                .init(id: $0.id, kind: $0.kind.rawValue, title: $0.title, peerAci: $0.peerAci)
            },
            messages: export.messages.map {
                .init(
                    id: $0.id,
                    conversationId: $0.conversationID,
                    timestamp: $0.timestamp,
                    direction: $0.direction.rawValue,
                    senderAci: $0.senderAci,
                    body: $0.body
                )
            },
            media: export.media.enumerated().map { offset, media in
                .init(
                    part: UInt32(offset + 1),
                    messageId: media.messageID,
                    position: media.position,
                    contentType: media.contentType,
                    fileName: media.fileName,
                    size: media.size,
                    durationMs: media.durationMs
                )
            }
        )
    }

    /// Part `index`: the existing `<index>.part` when an earlier run completed it, else written to `<index>.sealing`
    /// by `body` and renamed once complete (a failure deletes the partial file).
    private static func sealed(
        index: UInt32,
        directory: URL,
        session: HistoryTransferSession,
        body: (inout ChunkSealer, FileHandle) throws -> Void
    ) throws -> HistoryArchivePart {
        let final = url(of: index, in: directory)
        if !FileManager.default.fileExists(atPath: final.path) {
            let partial = url(of: index, in: directory, suffix: "sealing")
            do {
                var sealer = try ChunkSealer(
                    key: partKey(archiveKey: session.archiveKey, index: index),
                    nonce: partNonce
                )
                let output = try ProtectedFile.create(at: partial)
                do {
                    try body(&sealer, output)
                } catch {
                    try? output.close()
                    throw error
                }
                try output.close()
                try FileManager.default.moveItem(at: partial, to: final)
            } catch let failure as HistoryTransferFailure {
                try? FileManager.default.removeItem(at: partial)
                throw failure
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw HistoryTransferFailure.archiveFailed
            }
        }
        do {
            let digest = try AttachmentCipher.digest(ofFileAt: final)
            let size = try FileManager.default.attributesOfItem(atPath: final.path)[.size] as? NSNumber
            return HistoryArchivePart(index: index, url: final, size: size?.int64Value ?? 0, digest: digest)
        } catch {
            throw HistoryTransferFailure.archiveFailed
        }
    }

    /// `data` sealed in 1 MiB chunks (an empty document is one empty final chunk).
    private static func writeChunks(of data: Data, sealer: inout ChunkSealer, output: FileHandle) throws {
        var offset = data.startIndex
        repeat {
            let end = data.index(offset, offsetBy: AttachmentCipher.chunkSize, limitedBy: data.endIndex)
                ?? data.endIndex
            try ProtectedFile.write(sealer.seal(data[offset ..< end], final: end == data.endIndex), to: output)
            offset = end
        } while offset < data.endIndex
    }
}

/// Why an archive part did not open on the receiving side. Payload-free.
public enum HistoryArchiveReadError: Error, Equatable, Sendable {
    /// The ciphertext's SHA-256 is not the one the index (or the decision envelope) named: a transport failure,
    /// nothing was decrypted.
    case digestMismatch
    /// A chunk did not verify under the part key: tampering, truncation, a swapped part or the wrong key.
    case authenticationFailed
    /// The decrypted document is not the contract's JSON, or names another archive.
    case malformed
    /// The decision's `expiresAt` has passed on the importer's clock: nothing is downloaded or decrypted.
    case expired
}

/// The receiving side of a history archive — what MSGR-12.8-DESKTOP implements, and what the producer's tests open
/// the archive with: expiry first (an expired decision opens nothing), then the digest, then the part key's chunked
/// AEAD, then the document.
public enum HistoryArchiveReader {
    /// The plaintext of part `index`, after its digest verified.
    public static func open(
        part ciphertext: Data,
        index: UInt32,
        digest: Data,
        archiveKey: Data
    ) throws(HistoryArchiveReadError) -> Data {
        guard Data(SHA256.hash(data: ciphertext)) == digest else { throw .digestMismatch }
        guard let key = try? HistoryArchiver.partKey(archiveKey: archiveKey, index: index) else {
            throw .authenticationFailed
        }
        do {
            return try AttachmentCipher.open(ciphertext, key: key, nonce: HistoryArchiver.partNonce)
        } catch {
            throw .authenticationFailed
        }
    }

    /// The index part named by a decision envelope's `archive`, read at `now` (ms-epoch, the importer's clock): a
    /// decision at or after its `expiresAt` is refused (`expired`) before anything is decrypted, so the archive it
    /// names is never imported.
    public static func index(
        _ ciphertext: Data,
        archive: HistoryTransferEnvelope.Archive,
        now: Int64
    ) throws(HistoryArchiveReadError) -> HistoryArchiveIndex {
        guard now < archive.expiresAt else { throw .expired }
        let plaintext = try open(
            part: ciphertext,
            index: HistoryArchiver.indexPart,
            digest: archive.indexDigest,
            archiveKey: archive.archiveKey
        )
        guard let index = HistoryArchiveCodec.decode(HistoryArchiveIndex.self, from: plaintext),
              index.v == HistoryTransferRules.version, index.archiveId == archive.archiveId
        else { throw .malformed }
        return index
    }

    /// Part 0, the manifest.
    public static func manifest(
        _ ciphertext: Data,
        part: HistoryArchiveIndex.Part,
        archive: HistoryTransferEnvelope.Archive
    ) throws(HistoryArchiveReadError) -> HistoryArchiveManifest {
        let plaintext = try open(part: ciphertext, index: 0, digest: part.digest, archiveKey: archive.archiveKey)
        guard let manifest = HistoryArchiveCodec.decode(HistoryArchiveManifest.self, from: plaintext),
              manifest.v == HistoryTransferRules.version, manifest.archiveId == archive.archiveId
        else { throw .malformed }
        return manifest
    }
}
