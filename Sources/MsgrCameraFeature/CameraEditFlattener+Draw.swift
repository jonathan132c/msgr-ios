import CoreGraphics

/// MSGR-31.17-IOS: Draw's pass of THE flattener, run between the turn and the crop (`render`), so a stroke's unit
/// coordinates on the rotated picture land where the review showed them and a crop cuts them like the picture.
/// CoreGraphics only — no SwiftUI colour is resolved here (the inks are `MsgrCameraPenInk.cgColor`), nothing logs.
extension CameraEditFlattener {
    /// `image` (the rotated picture) with `strokes` drawn over it; `image` itself, untouched, when there is none, so a
    /// crop-and-rotate-only list renders exactly as before Draw existed.
    static func drawStrokes(on image: CGImage, strokes: [CameraStroke]) throws(CameraEditFlattenError) -> CGImage {
        guard !strokes.isEmpty else { return image }
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw .encodeFailed }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // The strokes' origin is top-left; CoreGraphics' is bottom-left.
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let shortSide = min(width, height)
        for stroke in strokes {
            let lineWidth = max(stroke.width * shortSide, 1)
            let points = stroke.points.map { CGPoint(x: $0.x * width, y: $0.y * height) }
            let ink = CameraSendStyle.penCGColor(stroke.color)
            if points.count == 1, let point = points.first {
                context.setFillColor(ink)
                context.fillEllipse(in: CGRect(
                    x: point.x - lineWidth / 2, y: point.y - lineWidth / 2, width: lineWidth, height: lineWidth
                ))
            } else {
                context.setStrokeColor(ink)
                context.setLineWidth(lineWidth)
                context.addLines(between: points)
                context.strokePath()
            }
        }
        guard let drawn = context.makeImage() else { throw .encodeFailed }
        return drawn
    }
}
