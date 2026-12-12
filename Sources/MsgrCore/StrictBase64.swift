import Foundation

/// The ONE strict base64 reader of the device-linking contract (MSGR-11.239-IOS; docs/provisioning.md): the wire
/// frames, the provisioning plaintext and the linking QR all decode through it, so the strictness cannot drift between
/// them.
///
/// Invariants:
/// - `canonicalDecode` accepts only canonical padded standard base64: non-empty, and re-encoding the decoded bytes
///   gives back exactly the same text (no missing or extra padding, no stray characters, no non-zero trailing bits).
/// - `isBase64URL` accepts only a non-empty run of `A-Z a-z 0-9 - _` (unpadded base64url's alphabet).
/// - Nothing here logs or echoes its input.
public enum StrictBase64 {
    /// The bytes of a canonical padded standard base64 string, else nil.
    public static func canonicalDecode(_ text: String) -> Data? {
        guard !text.isEmpty, let data = Data(base64Encoded: text),
              data.base64EncodedString() == text
        else { return nil }
        return data
    }

    /// Whether `text` is non-empty and made only of base64url's alphabet (`A-Z a-z 0-9 - _`).
    public static func isBase64URL(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "A" ... "Z", "a" ... "z", "0" ... "9", "-", "_": true
            default: false
            }
        }
    }
}
