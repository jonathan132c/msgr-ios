import Foundation

/// The padding every content document gets before encryption (MSGR-4.6-IOS, `docs/content-schema.md`), so a
/// ciphertext's length reveals only which 160-byte bucket the plaintext fell in.
///
/// Invariants: `pad` appends zero bytes up to the NEXT multiple of `blockSize` — always at least one byte, so 159 bytes
/// become 160 and 160 become 320; `unpad` strips every trailing 0x00 (a canonical JSON document never ends in one).
public enum ContentPadding {
    /// The padding bucket size in bytes.
    public static let blockSize = 160

    /// `content` followed by zero bytes up to `(count / 160 + 1) * 160`.
    public static func pad(_ content: Data) -> Data {
        let target = (content.count / blockSize + 1) * blockSize
        return content + Data(count: target - content.count)
    }

    /// `padded` without its trailing zero bytes.
    public static func unpad(_ padded: Data) -> Data {
        guard let last = padded.lastIndex(where: { $0 != 0 }) else { return Data() }
        return Data(padded[padded.startIndex ... last])
    }
}
