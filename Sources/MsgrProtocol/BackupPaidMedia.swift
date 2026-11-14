import CryptoKit
import Foundation
import MsgrStorage

/// Payload-free paid media failures; source failures never create completed-upload records.
public enum BackupPaidMediaFailure: Error, Equatable, Sendable {
    case sourceUnavailable
    case downloadFailed
    case digestMismatch
    case authenticationFailed
    case uploadFailed
    case accountingFailed
}

/// One chunked-AEAD encrypted source file (local attachment store or downloaded relay ciphertext) together with
/// the key, base nonce and plaintext size it must authenticate to before any of it is re-sealed.
public struct BackupMediaSourceFile: Sendable {
    public let url: URL
    public let key: Data
    public let nonce: Data
    public let expectedSize: Int64

    public init(url: URL, key: Data, nonce: Data, expectedSize: Int64) {
        self.url = url
        self.key = key
        self.nonce = nonce
        self.expectedSize = expectedSize
    }
}

/// The paid media codec: nonce-prefixed chunked AEAD under the attachment's HKDF media key.
public enum BackupPaidMedia {
    /// Authenticates source chunks and immediately re-seals them. Only ciphertext reaches `destination`;
    /// a missing, corrupt, truncated or wrong-sized source deletes the partial output, including a late tag failure.
    public static func reencrypt(
        _ source: BackupMediaSourceFile,
        mediaKey: Data,
        nonce: Data,
        to destination: URL
    ) throws(BackupPaidMediaFailure) -> BackupMediaCompletion {
        var succeeded = false
        defer {
            if !succeeded {
                try? FileManager.default.removeItem(at: destination)
            }
        }
        let output: BackupObjectSealer
        do {
            output = try BackupObjectSealer(key: mediaKey, nonce: nonce, destination: destination)
        } catch { throw .sourceUnavailable }
        defer { output.close() }
        var plaintextLength: Int64 = 0
        do {
            try AttachmentCipher.open(
                fileAt: source.url, key: source.key, nonce: source.nonce
            ) { chunk, _ throws(AttachmentCipherError) in
                plaintextLength += Int64(chunk.count)
                do { try output.write(chunk) } catch { throw .io }
            }
        } catch .authenticationFailed, .invalidKey, .invalidNonce {
            throw .authenticationFailed
        } catch { throw .sourceUnavailable }
        guard plaintextLength == source.expectedSize else { throw .authenticationFailed }
        do {
            let length = try output.finish()
            let digest = try AttachmentCipher.digest(ofFileAt: destination)
            succeeded = true
            return BackupMediaCompletion(
                nonce: nonce, digest: digest, sealedLength: length, plaintextLength: plaintextLength, completedAt: 0
            )
        } catch { throw .sourceUnavailable }
    }

    /// The pointer digest covers the whole object (including nonce); the nonce is also carried in the pointer.
    /// Restore must verify that digest before opening and require the prefix to match the pointer's nonce.
    public static func open(
        _ object: Data, key: Data, nonce: Data, digest: Data
    ) throws(BackupPaidMediaFailure) -> Data {
        guard object.prefix(AttachmentCipher.nonceSize) == nonce,
              Data(SHA256.hash(data: object)) == digest
        else { throw .digestMismatch }
        do {
            return try BackupArchive.open(object, key: key)
        } catch {
            throw .authenticationFailed
        }
    }
}
