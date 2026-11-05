import Foundation
import MsgrCore

/// Writes one sealed backup object (MSGR-9.4-IOS, docs/secure-backups.md "Sealed object"): the 12-byte random base
/// nonce as the object's first bytes, then the chunked AEAD of `docs/content-schema.md` (`AttachmentCipher`'s
/// `ChunkSealer`, unchanged) over everything written, under the archive key.
///
/// Invariants:
/// - The file is created with `FileProtectionType.complete` on iOS (`ProtectedFile`) before the first byte.
/// - Working memory is at most one 1 MiB plaintext chunk plus its sealed copy, whatever the archive's length: a chunk
///   is sealed as soon as more input follows it, and the last one (possibly short, or a full chunk) is sealed final
///   by `finish`, so the bytes are exactly `nonce || AttachmentCipher.seal(plaintext)`.
/// - Only ciphertext reaches the disk. A failed writer leaves a partial file its owner must delete.
final class BackupObjectSealer {
    private var sealer: ChunkSealer
    private let handle: FileHandle
    private var pending = Data()
    private var closed = false
    private(set) var objectSize: Int64

    init(key: Data, nonce: Data, destination: URL) throws(BackupArchiveError) {
        do {
            sealer = try ChunkSealer(key: key, nonce: nonce)
            handle = try ProtectedFile.create(at: destination)
            try ProtectedFile.write(nonce, to: handle)
        } catch {
            throw .sealFailed
        }
        objectSize = Int64(nonce.count)
    }

    deinit {
        close()
    }

    /// Adds `plaintext`, sealing every chunk that is now known not to be the last.
    func write(_ plaintext: Data) throws(BackupArchiveError) {
        pending.append(plaintext)
        let size = AttachmentCipher.chunkSize
        while pending.count > size {
            let chunk = pending.prefix(size)
            try emit(Data(chunk), final: false)
            pending = Data(pending.dropFirst(size))
        }
    }

    /// Seals what is left as the final chunk and closes the file; returns the object's length.
    @discardableResult
    func finish() throws(BackupArchiveError) -> Int64 {
        try emit(pending, final: true)
        pending = Data()
        do {
            try handle.synchronize()
        } catch {
            throw .sealFailed
        }
        close()
        return objectSize
    }

    func close() {
        guard !closed else { return }
        closed = true
        try? handle.close()
    }

    private func emit(_ chunk: Data, final: Bool) throws(BackupArchiveError) {
        do {
            let sealed = try sealer.seal(chunk, final: final)
            try ProtectedFile.write(sealed, to: handle)
            objectSize += Int64(sealed.count)
        } catch {
            throw .sealFailed
        }
    }
}

/// The secure-backup archive's whole pipeline and its in-memory forms (MSGR-9.4-IOS).
public enum BackupArchive {
    /// The base nonce's length: the first bytes of every sealed object.
    public static let nonceSize = AttachmentCipher.nonceSize

    /// What one sealed object is sealed under: the archive key and that object's fresh base nonce.
    public struct Sealing: Sendable {
        public let archiveKey: Data
        public let nonce: Data

        public init(archiveKey: Data, nonce: Data) {
            self.archiveKey = archiveKey
            self.nonce = nonce
        }
    }

    /// The production path: `writer`'s lines → gzip → `BackupObjectSealer` into a new protected file at `destination`.
    /// Returns the sealed object's length. On a throw the partial file is left for the caller to delete.
    public static func build(
        writer: BackupArchiveWriter,
        createdAt: Int64,
        tier: BackupTier,
        sealing: Sealing,
        to destination: URL
    ) throws(BackupArchiveError) -> Int64 {
        let sealer = try BackupObjectSealer(key: sealing.archiveKey, nonce: sealing.nonce, destination: destination)
        defer { sealer.close() }
        let gzip: GzipEncoder
        do {
            gzip = try GzipEncoder()
        } catch {
            throw .compressionFailed
        }
        let sink: (Data) throws(BackupArchiveError) -> Void = { data throws(BackupArchiveError) in
            try sealer.write(data)
        }
        try writer.write(createdAt: createdAt, tier: tier) { line throws(BackupArchiveError) in
            try gzip.write(Data(line.utf8), to: sink)
        }
        try gzip.finish(to: sink)
        guard !gzip.failed else { throw .compressionFailed }
        return try sealer.finish()
    }

    /// `plaintext` sealed in memory as an uploaded object: `nonce || AttachmentCipher.seal(plaintext)`.
    public static func seal(_ plaintext: Data, key: Data, nonce: Data) throws(AttachmentCipherError) -> Data {
        guard nonce.count == nonceSize else { throw .invalidNonce }
        return try nonce + AttachmentCipher.seal(plaintext, key: key, nonce: nonce)
    }

    /// The plaintext (the gzip bytes) of a sealed object: its first 12 bytes are the base nonce, the rest must open
    /// under `key` chunk by chunk (`.authenticationFailed` on any tampering, truncation or the wrong key).
    public static func open(_ object: Data, key: Data) throws(AttachmentCipherError) -> Data {
        guard object.count >= nonceSize + AttachmentCipher.tagSize else { throw .authenticationFailed }
        let nonce = Data(object.prefix(nonceSize))
        return try AttachmentCipher.open(Data(object.dropFirst(nonceSize)), key: key, nonce: nonce)
    }

    /// The archive lines (without their newlines) of a sealed object: opened, gunzipped and split. A tampered object
    /// is `.authenticationFailed`; broken gzip or text that is not UTF-8 is `BackupArchiveError.compressionFailed`.
    public static func lines(ofObject object: Data, key: Data) throws -> [String] {
        let gzipped = try open(object, key: key)
        let plaintext: Data
        do {
            plaintext = try GzipStream.decompress(gzipped)
        } catch {
            throw BackupArchiveError.compressionFailed
        }
        guard let text = String(data: plaintext, encoding: .utf8) else { throw BackupArchiveError.compressionFailed }
        return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }
}
