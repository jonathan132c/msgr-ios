import Foundation

/// The text a safety-number QR code carries (MSGR-2.7-IOS): the scannable fingerprint's bytes (LibSignalClient's
/// `ScannableFingerprint.encoding`, a small protobuf) as standard base64 with padding.
///
/// Why text: `AVMetadataMachineReadableCodeObject.stringValue` only hands back a string, so raw binary would not
/// survive a scan. The Android client (MSGR-2.6-ANDROID) must encode the same way for a cross-platform scan to match;
/// docs/safety-numbers.md pins it.
public enum SafetyNumberQRPayload {
    /// The QR code's text for `scannable`.
    public static func encode(_ scannable: Data) -> String {
        scannable.base64EncodedString()
    }

    /// The scannable bytes inside a scanned code's text, or nil when it is not base64 (or is empty). Surrounding
    /// whitespace is ignored. Whether the bytes are a fingerprint at all is for the comparison to decide.
    public static func decode(_ text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = Data(base64Encoded: trimmed), !data.isEmpty else { return nil }
        return data
    }
}
