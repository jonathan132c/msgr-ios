import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Renders a safety-number QR payload (`SafetyNumberQRPayload`) as a crisp bitmap with CoreImage's
/// `CIQRCodeGenerator` (MSGR-2.7-IOS). Builds on iOS and macOS, so `swift test` round-trips it through `CIDetector`.
enum SafetyNumberQRCode {
    /// Error correction "M" (15 %): the payload is ~100 characters, so the code stays small enough to scan at
    /// `SafetyNumberStyle.qrSize` while tolerating some glare.
    static let correctionLevel = "M"

    /// A black-on-white QR code for `payload`, each module `scale` pixels wide; nil for an empty payload or when
    /// CoreImage cannot render it.
    static func image(for payload: String, scale: CGFloat = 8) -> CGImage? {
        guard !payload.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = correctionLevel
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(scaled, from: scaled.extent)
    }
}
