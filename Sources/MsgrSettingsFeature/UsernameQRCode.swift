import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// The username share link as a QR code (MSGR-4.9-IOS): Core Image's `CIQRCodeGenerator`, no library, at error
/// correction level M. The payload is exactly the link string's UTF-8 bytes. The image is a mask — opaque modules on
/// a clear background — so the view tints the modules and lays them on its own tile color (both MsgrDesign tokens),
/// and no color is spelled here. Builds on macOS, so `swift test` decodes what it renders.
public enum UsernameQRCode {
    /// The error-correction level: M recovers about 15 % of the symbol.
    public static let correctionLevel = "M"

    /// The QR symbol for `link`, each module `scale` pixels square; nil only if Core Image produced nothing.
    public static func image(for link: String, scale: Int = 8) -> CGImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(link.utf8)
        generator.correctionLevel = correctionLevel
        guard let symbol = generator.outputImage else { return nil }
        // The generator draws black modules on white; inverting then masking to alpha leaves opaque modules on clear.
        let invert = CIFilter.colorInvert()
        invert.inputImage = symbol
        let mask = CIFilter.maskToAlpha()
        mask.inputImage = invert.outputImage
        guard let masked = mask.outputImage else { return nil }
        let factor = CGFloat(max(1, scale))
        let scaled = masked.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        // A context per render: CIContext is not Sendable, and the screen renders one symbol per username change.
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}
