#if DEBUG
    import CoreGraphics
    import CoreImage
    import CoreImage.CIFilterBuiltins
    import Foundation
    import ImageIO
    import UniformTypeIdentifiers

    /// DEBUG builds only (MSGR-31.12-IOS): the fixture camera's QR FRAME. A `qr-*` launch renders its code as a QR
    /// image (Core Image's `CIQRCodeGenerator`, black modules on white with a quiet zone, as a printed code reads)
    /// and the fixture frame source decodes that image with Core Image's `CIDetector` — so the UI tests feed the
    /// camera a picture and the chip comes from what was read out of it, never from already-decoded text. Compiled
    /// out of Release; no fixture file ships in the app.
    enum UITestCameraQRFrame {
        /// Pixels per QR module, and the white margin around the symbol, in pixels.
        static let moduleScale: CGFloat = 8
        static let quietZone: CGFloat = 32

        /// Core Image's first QR render and decode in a process are slow (the detector loads on first use), so a `qr-*`
        /// launch pays that once, off the main actor, as the shell builds the camera's actions — never inside the 1 s
        /// chip window of the first camera open. Idempotent: the work runs once per process.
        static func warmUp() {
            _ = warming
        }

        private static let warming = Task.detached(priority: .userInitiated) {
            _ = png(for: "msgr-warm-up").map(codes(in:))
        }

        /// A PNG of `code` drawn as a QR symbol; nil only if Core Image produced nothing.
        static func png(for code: String) -> Data? {
            let generator = CIFilter.qrCodeGenerator()
            generator.message = Data(code.utf8)
            generator.correctionLevel = "M"
            guard let symbol = generator.outputImage else { return nil }
            let scaled = symbol.transformed(by: CGAffineTransform(scaleX: moduleScale, y: moduleScale))
            let page = scaled.extent.insetBy(dx: -quietZone, dy: -quietZone)
            let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: page)
            guard let image = CIContext().createCGImage(scaled.composited(over: white), from: page) else { return nil }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return data as Data
        }

        /// The QR codes Core Image reads in the image `frame`, in detection order; none for an unreadable frame.
        static func codes(in frame: Data) -> [String] {
            guard let image = CIImage(data: frame),
                  let detector = CIDetector(
                      ofType: CIDetectorTypeQRCode,
                      context: CIContext(),
                      options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
                  )
            else { return [] }
            return detector.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        }
    }
#endif
