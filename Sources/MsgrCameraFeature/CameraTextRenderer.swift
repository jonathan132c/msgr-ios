import CoreGraphics
import CoreText
import Foundation
import MsgrDesign

/// Draws Add text's items into pixels (MSGR-31.18-IOS) with CoreText in the display font, `MsgrFont.displayBold`, at
/// `CameraTextLayout`'s centre and size — the ONE text pass the photo flattener and the clip burner share. CoreText and
/// CoreGraphics only (no UIKit), so it builds and is tested on macOS.
///
/// The font is never substituted: a face that does not resolve to the display font's PostScript name throws
/// `.fontUnavailable`, so a send fails closed (nothing sent, the capture kept) rather than shipping the system face.
enum CameraTextRenderer {
    /// The display font at `size` points; throws when `fontName` does not resolve to that exact face.
    static func displayFont(
        size: CGFloat, fontName: String = MsgrFont.displayBold
    ) throws(CameraEditFlattenError) -> CTFont {
        let font = CTFontCreateWithName(fontName as CFString, size, nil)
        guard CTFontCopyPostScriptName(font) as String == fontName else { throw .fontUnavailable }
        return font
    }

    /// Draws `texts` into `context`, whose user space is the `pictureSize` picture in pixels with CoreGraphics'
    /// bottom-left origin. Each line is centred on its item's centre (its typographic box, leading excluded).
    static func draw(
        _ texts: [CameraTextItem], in context: CGContext, pictureSize: CGSize, ink: CGColor,
        fontName: String = MsgrFont.displayBold
    ) throws(CameraEditFlattenError) {
        for item in texts {
            let font = try displayFont(
                size: CameraTextLayout.fontSize(for: item, pictureSize: pictureSize), fontName: fontName
            )
            let line = line(item.text, font: font, ink: ink)
            let bounds = CTLineGetBoundsWithOptions(line, .excludeTypographicLeading)
            let center = CameraTextLayout.pixelCenter(for: item, pictureSize: pictureSize)
            context.textMatrix = .identity
            context.textPosition = CGPoint(
                x: center.x - bounds.midX, y: pictureSize.height - center.y - bounds.midY
            )
            CTLineDraw(line, context)
        }
    }

    /// `texts` alone on a transparent `size` bitmap (the clip burner composites it over every frame).
    static func overlay(
        _ texts: [CameraTextItem], size: CGSize, ink: CGColor
    ) throws(CameraEditFlattenError) -> CGImage {
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { throw .encodeFailed }
        try draw(texts, in: context, pictureSize: CGSize(width: width, height: height), ink: ink)
        guard let image = context.makeImage() else { throw .encodeFailed }
        return image
    }

    /// One line of `text` in `font` and `ink`.
    static func line(_ text: String, font: CTFont, ink: CGColor) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
}
