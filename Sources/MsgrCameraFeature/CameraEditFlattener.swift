import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Why the edit list could not be flattened into the capture (MSGR-31.16-IOS). Payload-free.
public enum CameraEditFlattenError: Error, Equatable, Sendable {
    /// ImageIO could not decode the capture as an image.
    case undecodable
    /// The flattened picture could not be drawn or written.
    case encodeFailed
}

/// Flattens the review's `CameraEditList` into the capture's pixels (MSGR-31.16-IOS), ONLY when Send is tapped and off
/// the main actor, so the flattened bytes ride `CameraSendRequest.capture` into the shell's ONE capture send pipeline,
/// which strips the metadata and seals them — this is never a second pipeline.
///
/// - The capture is decoded at its FULL resolution (never the review's 2048 px display decode), so HD (MSGR-31.6-IOS)
///   still sends the original resolution of what remains after the crop.
/// - The EXIF orientation is baked into the pixels first, then the picture is turned in pixels (never by setting an
///   orientation tag), then drawn on (MSGR-31.17-IOS: Draw's strokes, CameraEditFlattener+Draw.swift), then cropped in
///   pixels.
/// - The result is a JPEG written with no properties dictionary (only the lossy-compression quality), so nothing of
///   the capture's metadata is copied; the send pipeline's metadata stripper still runs on it.
/// - An unedited list returns the capture's bytes unchanged.
/// - ImageIO and CoreGraphics only: no UIKit, so it builds and is tested on macOS. Nothing here logs or writes a file.
public enum CameraEditFlattener {
    /// The JPEG quality of the flattened picture: the send pipeline re-encodes it once more at its own quality, so this
    /// keeps the extra generation close to lossless.
    public static let quality = 0.95

    /// The flattened capture: `data` with `edits` applied, as JPEG bytes.
    public static func flatten(_ data: Data, edits: CameraEditList) throws(CameraEditFlattenError) -> Data {
        guard !edits.isIdentity else { return data }
        let image = try decodeFullResolution(data)
        return try encode(render(image, edits: edits))
    }

    /// `image` turned, drawn on (MSGR-31.17-IOS's strokes, `drawStrokes`) and cropped as `edits` says. The review's
    /// preview draws its display-sized decode through this same function, so what is shown is what is sent.
    static func render(_ image: CGImage, edits: CameraEditList) throws(CameraEditFlattenError) -> CGImage {
        let size = CGSize(width: image.width, height: image.height)
        let rotated = try drawStrokes(on: rotate(image, quarterTurns: edits.quarterTurns), strokes: edits.strokes)
        let crop = edits.resolvedCropRect(for: size)
        guard crop != CGRect(x: 0, y: 0, width: rotated.width, height: rotated.height) else { return rotated }
        guard let cropped = rotated.cropping(to: crop) else { throw .encodeFailed }
        return cropped
    }

    /// Decodes the capture at its full resolution with its EXIF orientation applied.
    static func decodeFullResolution(_ data: Data) throws(CameraEditFlattenError) -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { throw .undecodable }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw .undecodable
        }
        return image
    }

    /// `image` turned `quarterTurns` × 90° clockwise, drawn into a new bitmap.
    private static func rotate(_ image: CGImage, quarterTurns: Int) throws(CameraEditFlattenError) -> CGImage {
        guard quarterTurns != 0 else { return image }
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let odd = !quarterTurns.isMultiple(of: 2)
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: odd ? image.height : image.width, height: odd ? image.width : image.height,
            bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw .encodeFailed }
        // CoreGraphics' y axis points up, so a clockwise turn is a negative angle; each translation moves the turned
        // picture back into the bitmap.
        let translation = switch quarterTurns {
        case 1: CGPoint(x: 0, y: width)
        case 2: CGPoint(x: width, y: height)
        default: CGPoint(x: height, y: 0)
        }
        context.translateBy(x: translation.x, y: translation.y)
        context.rotate(by: -CGFloat(quarterTurns) * .pi / 2)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let turned = context.makeImage() else { throw .encodeFailed }
        return turned
    }

    /// A JPEG of `image` with no properties dictionary.
    private static func encode(_ image: CGImage) throws(CameraEditFlattenError) -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
        ) else { throw .encodeFailed }
        CGImageDestinationSetProperties(
            destination, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw .encodeFailed }
        return output as Data
    }
}
