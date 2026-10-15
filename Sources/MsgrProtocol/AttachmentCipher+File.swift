import CryptoKit
import Foundation

/// What sealing a file produced: the plaintext and ciphertext lengths and the SHA-256 of the ciphertext (the digest the
/// content document names).
public struct SealedAttachment: Equatable, Sendable {
    public let plaintextSize: Int64
    public let ciphertextSize: Int64
    public let digest: Data

    public init(plaintextSize: Int64, ciphertextSize: Int64, digest: Data) {
        self.plaintextSize = plaintextSize
        self.ciphertextSize = ciphertextSize
        self.digest = digest
    }
}

/// The streaming half of `AttachmentCipher`: files are read and written one chunk at a time through `FileHandle`, so a
/// 100 MiB attachment never sits in memory. Output files are created with `FileProtectionType.complete` on iOS
/// (`ProtectedFile`) before the first byte is written.
public extension AttachmentCipher {
    /// Seals the file at `source` into a new file at `destination` and hashes the ciphertext as it is written.
    static func seal(
        fileAt source: URL,
        to destination: URL,
        key: Data,
        nonce: Data
    ) throws(AttachmentCipherError) -> SealedAttachment {
        var sealer = try ChunkSealer(key: key, nonce: nonce)
        var hasher = SHA256()
        var plaintextSize: Int64 = 0
        var ciphertextSize: Int64 = 0
        let output = try ProtectedFile.create(at: destination)
        defer { try? output.close() }
        try forEachWindow(of: source, size: chunkSize) { chunk, last throws(AttachmentCipherError) in
            let sealed = try sealer.seal(chunk, final: last)
            hasher.update(data: sealed)
            plaintextSize += Int64(chunk.count)
            ciphertextSize += Int64(sealed.count)
            try ProtectedFile.write(sealed, to: output)
        }
        return SealedAttachment(
            plaintextSize: plaintextSize,
            ciphertextSize: ciphertextSize,
            digest: Data(hasher.finalize())
        )
    }

    /// Seals in-memory `plaintext` into a new file at `destination` (ciphertext only ever reaches the disk).
    static func seal(
        _ plaintext: Data,
        to destination: URL,
        key: Data,
        nonce: Data
    ) throws(AttachmentCipherError) -> SealedAttachment {
        let sealed = try seal(plaintext, key: key, nonce: nonce)
        let output = try ProtectedFile.create(at: destination)
        defer { try? output.close() }
        try ProtectedFile.write(sealed, to: output)
        return SealedAttachment(
            plaintextSize: Int64(plaintext.count),
            ciphertextSize: Int64(sealed.count),
            digest: Data(SHA256.hash(data: sealed))
        )
    }

    /// Opens the sealed file at `source` chunk by chunk, handing each verified plaintext chunk to `body` (in order;
    /// `last` on the final one). Throws `.authenticationFailed` on any tampering, truncation or trailing bytes — only
    /// after `body` has seen the chunks that verified, so a caller that writes them must discard its output on a throw.
    static func open(
        fileAt source: URL,
        key: Data,
        nonce: Data,
        body: (Data, Bool) throws(AttachmentCipherError) -> Void
    ) throws(AttachmentCipherError) {
        var opener = try ChunkOpener(key: key, nonce: nonce)
        try forEachWindow(of: source, size: sealedChunkSize) { sealed, last throws(AttachmentCipherError) in
            try body(opener.open(sealed, final: last), last)
        }
    }

    /// The SHA-256 of the file at `url`, read chunk by chunk.
    static func digest(ofFileAt url: URL) throws(AttachmentCipherError) -> Data {
        var hasher = SHA256()
        try forEachWindow(of: url, size: sealedChunkSize) { data, _ in hasher.update(data: data) }
        return Data(hasher.finalize())
    }

    /// Reads `url` in windows of `size` bytes with one window of lookahead, so `body` learns which window is the last;
    /// an empty file is one empty last window.
    internal static func forEachWindow(
        of url: URL,
        size: Int,
        _ body: (Data, Bool) throws(AttachmentCipherError) -> Void
    ) throws(AttachmentCipherError) {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw .io
        }
        defer { try? handle.close() }
        func next() throws(AttachmentCipherError) -> Data {
            do {
                return try handle.read(upToCount: size) ?? Data()
            } catch {
                throw .io
            }
        }
        var current = try next()
        while true {
            let following = current.count < size ? Data() : try next()
            let last = following.isEmpty
            try body(current, last)
            if last {
                return
            }
            current = following
        }
    }
}

/// Files that hold attachment bytes (ciphertext, or a decrypted temp file): created with
/// `FileProtectionType.complete` on iOS — unreadable while the device is locked — before anything is written.
enum ProtectedFile {
    /// Creates (replacing) an empty protected file at `url` and opens it for writing.
    static func create(at url: URL) throws(AttachmentCipherError) -> FileHandle {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw .io
        }
        try? manager.removeItem(at: url)
        guard manager.createFile(atPath: url.path, contents: nil, attributes: attributes),
              let handle = try? FileHandle(forWritingTo: url)
        else { throw .io }
        return handle
    }

    static func write(_ data: Data, to handle: FileHandle) throws(AttachmentCipherError) {
        do {
            try handle.write(contentsOf: data)
        } catch {
            throw .io
        }
    }

    /// The creation attributes: `.complete` protection on iOS; none where the attribute does not exist (macOS).
    static var attributes: [FileAttributeKey: Any]? {
        #if os(iOS)
            [.protectionKey: FileProtectionType.complete]
        #else
            nil
        #endif
    }
}
