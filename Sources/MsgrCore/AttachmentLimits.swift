/// The attachment size arithmetic both the composer and the send path check against (MSGR-5.5-IOS), as pure values.
///
/// Invariants:
/// - The cap is the server's (`ATTACHMENT_MAX_BYTES`, MSGR-5.1-SERVER: 100 MiB) and it applies to the CIPHERTEXT the
///   object store receives — the `contentLength` the upload URL is signed for — not to the plaintext. A file of exactly
///   100 MiB seals to 100 MiB + 1 600 bytes of tags and is refused, here, before any request.
/// - `sealedSize` is the chunked AEAD contract's output length (docs/content-schema.md): 1 MiB plaintext chunks, the
///   last possibly short, an empty input being one empty chunk, each followed by a 16-byte tag.
public enum AttachmentLimits {
    /// The most ciphertext bytes one attachment may carry (the server's `ATTACHMENT_MAX_BYTES`).
    public static let maxCiphertextBytes: Int64 = 104_857_600
    /// The chunked AEAD's plaintext chunk size: 1 MiB.
    public static let chunkSize = 1_048_576
    /// The AES-GCM tag each chunk carries.
    public static let tagSize = 16
    /// The long edge every sent image is downscaled to (standard quality).
    public static let maxImagePixel = 2048
    /// The standard video size (MSGR-5.5-IOS, applied to camera sends by MSGR-31.14-IOS): a clip is fitted within
    /// 1280 × 720 on its long / short edge, orientation kept; a smaller clip keeps its size.
    public static let maxVideoLongEdge = 1280
    public static let maxVideoShortEdge = 720

    /// Whether a clip of `width` × `height` (as displayed) exceeds the standard video size.
    public static func exceedsStandardVideoSize(width: Double, height: Double) -> Bool {
        max(width, height) > Double(maxVideoLongEdge) || min(width, height) > Double(maxVideoShortEdge)
    }

    /// How many chunks `plaintextCount` bytes seal into: at least one (an empty input is one empty final chunk).
    public static func chunkCount(plaintextCount: Int64) -> Int64 {
        let chunk = Int64(chunkSize)
        return max(1, (max(plaintextCount, 0) + chunk - 1) / chunk)
    }

    /// The sealed (ciphertext) length of `plaintextCount` bytes: the plaintext plus one 16-byte tag per chunk.
    public static func sealedSize(plaintextCount: Int64) -> Int64 {
        max(plaintextCount, 0) + Int64(tagSize) * chunkCount(plaintextCount: plaintextCount)
    }

    /// Whether `plaintextCount` bytes may be sent: its sealed size is within the server's cap.
    public static func fits(plaintextCount: Int64) -> Bool {
        sealedSize(plaintextCount: plaintextCount) <= maxCiphertextBytes
    }
}
