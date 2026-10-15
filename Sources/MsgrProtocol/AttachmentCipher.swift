import CryptoKit
import Foundation
import MsgrCore
import Security

/// Why an attachment could not be sealed or opened. Payload-free: no case carries a key, a nonce or a byte.
public enum AttachmentCipherError: Error, Equatable, Sendable {
    /// The key is not 32 bytes.
    case invalidKey
    /// The base nonce is not 12 bytes.
    case invalidNonce
    /// A chunk's tag did not verify: a flipped bit, a swapped or dropped chunk, a truncated stream, trailing bytes
    /// after
    /// the final chunk, or the wrong key.
    case authenticationFailed
    /// The SHA-256 of the ciphertext is not the digest the sender named.
    case digestMismatch
    /// A file could not be read or written.
    case io
    /// More chunks than a 32-bit chunk counter can name.
    case tooLarge
}

/// The attachment blob cipher (MSGR-5.5-IOS): the cross-client chunked AEAD contract of docs/content-schema.md, built
/// on Apple CryptoKit's AES-256-GCM. This is NOT message cryptography — message and session crypto stay
/// LibSignalClient's;
/// the blob's key and nonce travel only inside a Signal-encrypted content document.
///
/// Contract (identical in MSGR-5.4-ANDROID, MSGR-5.5-IOS, MSGR-9.2-ANDROID and MSGR-9.3-IOS):
/// - plaintext is split into 1 MiB (1 048 576-byte) chunks, the last possibly shorter; an empty input is ONE empty
///   final chunk;
/// - chunk `i` (from 0) is sealed with the 12-byte base nonce whose last 4 bytes are XORed with `i` as a big-endian
///   uint32, and AAD = `i` as a big-endian uint32 followed by one byte, 0x01 on the final chunk and 0x00 otherwise;
/// - the output is each chunk's ciphertext followed by its 16-byte tag, concatenated.
///
/// So no two chunks share a nonce, and reordering, dropping, truncating or appending fails `open`: a reader always
/// treats the chunk that ends the stream as final, which only verifies if the sender sealed it as final.
public enum AttachmentCipher {
    public static let keySize = 32
    public static let nonceSize = 12
    public static let tagSize = AttachmentLimits.tagSize
    public static let chunkSize = AttachmentLimits.chunkSize
    /// One sealed chunk's maximum length on the wire.
    public static let sealedChunkSize = chunkSize + tagSize

    /// A fresh random 32-byte key (`SymmetricKey(size: .bits256)`).
    public static func generateKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// A fresh random 12-byte base nonce (`SecRandomCopyBytes`).
    public static func generateNonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: nonceSize)
        guard SecRandomCopyBytes(kSecRandomDefault, nonceSize, &bytes) == errSecSuccess else {
            // Fall back to CryptoKit's generator rather than ever returning a predictable nonce.
            return SymmetricKey(size: .bits128).withUnsafeBytes { Data($0.prefix(nonceSize)) }
        }
        return Data(bytes)
    }

    /// Seals `plaintext` in memory under `key` / `nonce`.
    public static func seal(_ plaintext: Data, key: Data, nonce: Data) throws(AttachmentCipherError) -> Data {
        var sealer = try ChunkSealer(key: key, nonce: nonce)
        var output = Data()
        output.reserveCapacity(Int(AttachmentLimits.sealedSize(plaintextCount: Int64(plaintext.count))))
        var offset = plaintext.startIndex
        repeat {
            let end = plaintext.index(offset, offsetBy: chunkSize, limitedBy: plaintext.endIndex) ?? plaintext.endIndex
            output += try sealer.seal(plaintext[offset ..< end], final: end == plaintext.endIndex)
            offset = end
        } while offset < plaintext.endIndex
        return output
    }

    /// Opens `ciphertext` in memory; throws unless every chunk verifies and the stream ends on a final chunk.
    public static func open(_ ciphertext: Data, key: Data, nonce: Data) throws(AttachmentCipherError) -> Data {
        var opener = try ChunkOpener(key: key, nonce: nonce)
        var output = Data()
        var offset = ciphertext.startIndex
        repeat {
            let end = ciphertext.index(offset, offsetBy: sealedChunkSize, limitedBy: ciphertext.endIndex)
                ?? ciphertext.endIndex
            output += try opener.open(ciphertext[offset ..< end], final: end == ciphertext.endIndex)
            offset = end
        } while offset < ciphertext.endIndex
        return output
    }

    /// The nonce of chunk `index`: the base nonce with its last 4 bytes XORed with `index` big-endian.
    static func chunkNonce(base: Data, index: UInt32) -> Data {
        var nonce = [UInt8](base)
        let counter = withUnsafeBytes(of: index.bigEndian) { [UInt8]($0) }
        for offset in 0 ..< 4 {
            nonce[nonceSize - 4 + offset] ^= counter[offset]
        }
        return Data(nonce)
    }

    /// The AAD of chunk `index`: `index` big-endian, then 0x01 when final, else 0x00.
    static func associatedData(index: UInt32, final: Bool) -> Data {
        var aad = withUnsafeBytes(of: index.bigEndian) { Data($0) }
        aad.append(final ? 1 : 0)
        return aad
    }

    static func validated(key: Data, nonce: Data) throws(AttachmentCipherError) -> SymmetricKey {
        guard key.count == keySize else { throw .invalidKey }
        guard nonce.count == nonceSize else { throw .invalidNonce }
        return SymmetricKey(data: key)
    }
}

/// Seals one stream chunk after another, counting chunk indexes; the caller says which chunk is final.
struct ChunkSealer {
    private let key: SymmetricKey
    private let nonce: Data
    private var index: UInt32 = 0
    private var finished = false

    init(key: Data, nonce: Data) throws(AttachmentCipherError) {
        self.key = try AttachmentCipher.validated(key: key, nonce: nonce)
        self.nonce = nonce
    }

    /// `chunk` (at most 1 MiB) sealed as ciphertext || tag.
    mutating func seal(_ chunk: Data, final: Bool) throws(AttachmentCipherError) -> Data {
        guard !finished, chunk.count <= AttachmentCipher.chunkSize else { throw .authenticationFailed }
        do {
            let box = try AES.GCM.seal(
                chunk,
                using: key,
                nonce: AES.GCM.Nonce(data: AttachmentCipher.chunkNonce(base: nonce, index: index)),
                authenticating: AttachmentCipher.associatedData(index: index, final: final)
            )
            try advance(final: final)
            return box.ciphertext + box.tag
        } catch let error as AttachmentCipherError {
            throw error
        } catch {
            throw .authenticationFailed
        }
    }

    private mutating func advance(final: Bool) throws(AttachmentCipherError) {
        finished = final
        guard index < UInt32.max else { throw .tooLarge }
        index += 1
    }
}

/// Opens one sealed chunk after another, counting chunk indexes; the caller says whether the chunk ends the stream.
struct ChunkOpener {
    private let key: SymmetricKey
    private let nonce: Data
    private var index: UInt32 = 0
    private var finished = false

    init(key: Data, nonce: Data) throws(AttachmentCipherError) {
        self.key = try AttachmentCipher.validated(key: key, nonce: nonce)
        self.nonce = nonce
    }

    /// The plaintext of `sealed` (ciphertext || tag), verified with the AAD for `final`.
    mutating func open(_ sealed: Data, final: Bool) throws(AttachmentCipherError) -> Data {
        guard !finished, sealed.count >= AttachmentCipher.tagSize,
              sealed.count <= AttachmentCipher.sealedChunkSize
        else { throw .authenticationFailed }
        let split = sealed.index(sealed.endIndex, offsetBy: -AttachmentCipher.tagSize)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: AttachmentCipher.chunkNonce(base: nonce, index: index)),
                ciphertext: sealed[sealed.startIndex ..< split],
                tag: sealed[split...]
            )
            let plaintext = try AES.GCM.open(
                box,
                using: key,
                authenticating: AttachmentCipher.associatedData(index: index, final: final)
            )
            finished = final
            guard index < UInt32.max else { throw AttachmentCipherError.tooLarge }
            index += 1
            return plaintext
        } catch let error as AttachmentCipherError {
            throw error
        } catch {
            throw .authenticationFailed
        }
    }
}
