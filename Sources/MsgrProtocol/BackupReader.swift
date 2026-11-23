import Foundation
import MsgrCore

/// Why a sealed backup object could not be read. Payload-free: no case carries a key, a byte or a record.
public enum BackupReadFailure: Error, Equatable, Sendable {
    /// The FIRST chunk did not open under the archive key: the wrong recovery key (or a first chunk that was tampered
    /// with — AES-GCM cannot tell the two apart). Nothing was handed on.
    case wrongKey
    /// Chunk `chunk` (from 0) did not open: a flipped bit, a dropped, swapped or truncated chunk, trailing bytes, or a
    /// final chunk that was not sealed final.
    case corrupted(chunk: UInt32)
    /// Every chunk opened, but the plaintext is not an archive: broken gzip, text that is not UTF-8, a first line
    /// that is not the version-1 header, a second header, or a line the strict schema refuses.
    case invalidArchive
    /// The object could not be read from disk.
    case io
    /// The read was cancelled; whatever was handed on must be discarded.
    case cancelled
}

/// What a fully verified archive held.
public struct BackupArchiveSummary: Equatable, Sendable {
    public let createdAt: Int64
    public let tier: BackupTier
    /// Records after the header.
    public let records: Int
}

/// Reads one sealed secure-backup object (MSGR-9.6-IOS; docs/secure-backups.md "Sealed object" and "Restore"): the
/// first 12 bytes are the base nonce, then the chunked AEAD of docs/content-schema.md (`AttachmentCipher`'s
/// `ChunkOpener`, unchanged) over the gzip of the archive's UTF-8 JSON lines.
///
/// Invariants:
/// - Streaming and bounded: the file is read one sealed chunk (1 MiB + tag) at a time with one chunk of lookahead (so
///   the chunk that ends the file is opened as final), gunzipped through `GzipDecoder` and split into lines as it goes.
///   Working memory is a couple of chunks and one line (at most `maxLineLength`), never the archive.
/// - Every line is decoded by the strict schema (`BackupArchiveRecord(line:)`); the first must be the `v` 1 header.
/// - `record` sees each record as soon as its chunk verified — BEFORE later chunks are checked. A caller must only
///   STAGE what it is handed and act on it after `read` returned; any throw means the whole archive is refused.
/// - Nothing here logs.
public struct BackupReader: Sendable {
    /// The longest line accepted (a message with a long body and its pointers stays far below it).
    public static let maxLineLength = 4 * 1024 * 1024

    private let archiveKey: Data
    private let isCancelled: @Sendable () -> Bool

    /// `isCancelled` is polled once per chunk (production: `Task.isCancelled`).
    public init(archiveKey: Data, isCancelled: @escaping @Sendable () -> Bool = { Task.isCancelled }) {
        self.archiveKey = archiveKey
        self.isCancelled = isCancelled
    }

    /// Verifies, gunzips and decodes the object at `source`, handing every record after the header to `record` in
    /// order. Returns the header and the record count once the final chunk and the gzip trailer verified.
    @discardableResult
    public func read(
        objectAt source: URL,
        record: (BackupArchiveRecord) throws(BackupReadFailure) -> Void
    ) throws(BackupReadFailure) -> BackupArchiveSummary {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: source)
        } catch {
            throw .io
        }
        defer { try? handle.close() }
        let nonce = try Self.read(handle, AttachmentCipher.nonceSize)
        guard nonce.count == AttachmentCipher.nonceSize else { throw .wrongKey }
        var opener: ChunkOpener
        do {
            opener = try ChunkOpener(key: archiveKey, nonce: nonce)
        } catch {
            throw .wrongKey
        }
        let gzip: GzipDecoder
        do {
            gzip = try GzipDecoder()
        } catch {
            throw .invalidArchive
        }
        var lines = LineSplitter()
        var index: UInt32 = 0
        var current = try Self.read(handle, AttachmentCipher.sealedChunkSize)
        while true {
            guard !isCancelled() else { throw .cancelled }
            let following = current.count < AttachmentCipher.sealedChunkSize
                ? Data() : try Self.read(handle, AttachmentCipher.sealedChunkSize)
            let last = following.isEmpty
            let plaintext: Data
            do {
                plaintext = try opener.open(current, final: last)
            } catch {
                throw index == 0 ? .wrongKey : .corrupted(chunk: index)
            }
            try feed(gzip, plaintext, into: &lines, record)
            if last {
                break
            }
            current = following
            index += 1
        }
        do {
            try gzip.finish { (data: Data) throws(BackupReadFailure) in try lines.append(data, record) }
        } catch let .sink(failure) {
            throw failure
        } catch {
            throw .invalidArchive
        }
        return try lines.finish()
    }

    private func feed(
        _ gzip: GzipDecoder,
        _ plaintext: Data,
        into lines: inout LineSplitter,
        _ record: (BackupArchiveRecord) throws(BackupReadFailure) -> Void
    ) throws(BackupReadFailure) {
        do {
            try gzip.write(plaintext) { (data: Data) throws(BackupReadFailure) in try lines.append(data, record) }
        } catch let .sink(failure) {
            throw failure
        } catch {
            throw .invalidArchive
        }
    }

    private static func read(_ handle: FileHandle, _ count: Int) throws(BackupReadFailure) -> Data {
        do {
            return try handle.read(upToCount: count) ?? Data()
        } catch {
            throw .io
        }
    }
}

/// Splits inflated bytes into `\n`-terminated lines and decodes each through the strict schema.
private struct LineSplitter {
    var pending = Data()
    var header: (createdAt: Int64, tier: BackupTier)?
    var count = 0

    mutating func append(
        _ data: Data,
        _ record: (BackupArchiveRecord) throws(BackupReadFailure) -> Void
    ) throws(BackupReadFailure) {
        pending.append(data)
        var start = pending.startIndex
        while let newline = pending[start...].firstIndex(of: 0x0A) {
            try decode(Data(pending[start ..< newline]), record)
            start = pending.index(after: newline)
        }
        pending = Data(pending[start...])
        guard pending.count <= BackupReader.maxLineLength else { throw .invalidArchive }
    }

    /// The summary, once the last line ended with its newline (the writer ends every line with one).
    mutating func finish() throws(BackupReadFailure) -> BackupArchiveSummary {
        guard pending.isEmpty, let header else { throw .invalidArchive }
        return BackupArchiveSummary(createdAt: header.createdAt, tier: header.tier, records: count)
    }

    private mutating func decode(
        _ bytes: Data,
        _ record: (BackupArchiveRecord) throws(BackupReadFailure) -> Void
    ) throws(BackupReadFailure) {
        guard let text = String(data: bytes, encoding: .utf8), let decoded = BackupArchiveRecord(line: text) else {
            throw .invalidArchive
        }
        if case let .header(createdAt, tier) = decoded {
            guard header == nil else { throw .invalidArchive }
            header = (createdAt, tier)
            return
        }
        guard header != nil else { throw .invalidArchive }
        count += 1
        try record(decoded)
    }
}
