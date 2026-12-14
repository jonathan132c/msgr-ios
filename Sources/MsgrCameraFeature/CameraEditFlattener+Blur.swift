import CoreGraphics
import CoreImage
import Metal

/// MSGR-31.8-IOS: Blur faces' pass of THE flattener, run between the turn and the strokes (`render`), so a blur area's
/// unit rectangle on the rotated picture lands where the review showed it, ink and text stay sharp over it, and a crop
/// cuts it like the picture. CoreGraphics and CoreImage only (no UIKit), so it builds and is tested on macOS; the
/// pixels never leave the process — nothing here logs, writes a file or reaches a network.
extension CameraEditFlattener {
    /// A Gaussian sigma never falls below this many pixels, so a tiny area is still unrecognisable.
    static let minimumBlurSigma: CGFloat = 4

    /// `image` redrawn into the flattener's standard bitmap (the image's RGB colour space, no alpha, no interpolation).
    /// The blur pass starts from this, so `redraw(image)` is exactly what every pixel OUTSIDE a blur area keeps.
    static func redraw(_ image: CGImage) throws(CameraEditFlattenError) -> CGImage {
        let (context, _) = try standardContext(for: image)
        guard let redrawn = context.makeImage() else { throw .encodeFailed }
        return redrawn
    }

    /// The ONE CoreImage context every blur pass shares (a context is expensive to make; Apple recommends reusing one,
    /// and it is thread-safe). On the GPU where there is one; the software renderer only where there is none (a VM).
    private static let blurContext = CIContext(
        options: [.useSoftwareRenderer: MTLCreateSystemDefaultDevice() == nil]
    )

    /// `image` (the rotated picture) with every area of `areas` blurred strongly; `image` itself, untouched, when there
    /// is none, so a blur-less list renders exactly as before Blur faces existed. Only the pixels inside the ellipse
    /// inscribed in an area's integral rectangle change — the shape `CameraBlurOverlay` outlines: each is the Gaussian
    /// blur of that rectangle's own pixels (edge-extended, so nothing from outside bleeds in), drawn back clipped to
    /// the ellipse.
    static func blurFaces(on image: CGImage, areas: [CameraBlurArea]) throws(CameraEditFlattenError) -> CGImage {
        guard !areas.isEmpty else { return image }
        let (context, space) = try standardContext(for: image)
        guard let base = context.makeImage() else { throw .encodeFailed }
        let ci = blurContext
        let height = image.height
        for area in areas {
            let rect = area.pixelRect(width: image.width, height: height)
            let sigma = max(CameraEditList.blurRadiusFraction * min(rect.width, rect.height), minimumBlurSigma)
            // CoreImage and CoreGraphics both put the origin at the bottom left.
            let flipped = CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height)
            let blurred = CIImage(cgImage: base)
                .cropped(to: flipped)
                .clampedToExtent()
                .applyingGaussianBlur(sigma: sigma)
                .cropped(to: flipped)
            guard let patch = ci.createCGImage(blurred, from: flipped, format: .RGBA8, colorSpace: space) else {
                throw .encodeFailed
            }
            context.saveGState()
            context.addEllipse(in: flipped)
            context.clip()
            context.draw(patch, in: flipped)
            context.restoreGState()
        }
        guard let result = context.makeImage() else { throw .encodeFailed }
        return result
    }

    /// A bitmap context in the flattener's standard format holding `image`, and the colour space it uses.
    private static func standardContext(
        for image: CGImage
    ) throws(CameraEditFlattenError) -> (CGContext, CGColorSpace) {
        let space = colorSpace(of: image)
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw .encodeFailed }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (context, space)
    }
}
