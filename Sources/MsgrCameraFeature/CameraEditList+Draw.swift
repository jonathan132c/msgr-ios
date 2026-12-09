import CoreGraphics

/// Draw's three pen widths (MSGR-31.17-IOS); their on-screen sizes are `CameraSendStyle.penWidth(_:)`.
public enum CameraPenWidth: String, CaseIterable, Sendable {
    case thin
    case medium
    case thick
}

/// Draw's pen colours (MSGR-31.17-IOS, design/msgr/CameraSend.dc.html's palette): white, ink-blue, ink-purple, warn-1
/// and tint-green. Their values are MsgrDesign's `MsgrCameraPenInk`, through `CameraSendStyle.penColor(_:)`.
public enum CameraPenColor: String, CaseIterable, Sendable {
    case white
    case inkBlue
    case inkPurple
    case warn1
    case tintGreen
}

/// One freehand stroke of Draw (MSGR-31.17-IOS): an entry of the review's ONE `CameraEditList`, never a second list.
///
/// - `points` are unit coordinates of the ROTATED picture (origin top-left) — the free crop's space — so a stroke keeps
///   covering the same part of the picture when the picture turns, and a crop never moves it.
/// - `width` is the line's width as a share of the rotated picture's SHORTER side, so the flatten at full resolution
///   draws the same relative line the preview showed (and a turn does not change it).
public struct CameraStroke: Hashable, Sendable {
    public let points: [CGPoint]
    public let width: CGFloat
    public let color: CameraPenColor

    public init(points: [CGPoint], width: CGFloat, color: CameraPenColor) {
        self.points = points
        self.width = width
        self.color = color
    }

    /// The stroke with its points clamped inside the picture and a positive width; nil for a stroke with no point.
    var sanitized: CameraStroke? {
        guard !points.isEmpty else { return nil }
        let clamped = points.map { CGPoint(x: min(max($0.x, 0), 1), y: min(max($0.y, 0), 1)) }
        return CameraStroke(points: clamped, width: max(width, 0), color: color)
    }

    /// The stroke on the picture turned 90° clockwise: (x, y) → (1 − y, x), the free crop's turn.
    var turnedClockwise: CameraStroke {
        CameraStroke(points: points.map { CGPoint(x: 1 - $0.y, y: $0.x) }, width: width, color: color)
    }
}

/// MSGR-31.17-IOS: Draw's entries in THE edit list, and the pure geometry that maps the review's preview (the turned,
/// cropped picture drawn in `fitted`) to and from the rotated picture's unit space.
public extension CameraEditList {
    /// Adds a stroke (points clamped inside the picture). A stroke with no point is dropped.
    mutating func addStroke(_ stroke: CameraStroke) {
        guard let stroke = stroke.sanitized else { return }
        strokes.append(stroke)
    }

    /// Undo stroke: removes ONLY the last stroke; nothing when there is none.
    mutating func undoLastStroke() {
        guard !strokes.isEmpty else { return }
        strokes.removeLast()
    }

    /// The point `point` (in the view, over `fitted`, where the turned and cropped picture of a `pixelSize` capture is
    /// drawn) lands on, in unit coordinates of the rotated picture, clamped inside it.
    func unitPoint(fromView point: CGPoint, fitted: CGRect, pixelSize: CGSize) -> CGPoint {
        let rotated = wholeRotatedSize(for: pixelSize)
        guard fitted.width > 0, fitted.height > 0 else { return .zero }
        let crop = resolvedCropRect(for: pixelSize)
        let x = (crop.minX + (point.x - fitted.minX) / fitted.width * crop.width) / rotated.width
        let y = (crop.minY + (point.y - fitted.minY) / fitted.height * crop.height) / rotated.height
        return CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
    }

    /// Where the rotated picture's unit point `unit` is drawn in the view over `fitted` (the inverse of `unitPoint`).
    func viewPoint(fromUnit unit: CGPoint, fitted: CGRect, pixelSize: CGSize) -> CGPoint {
        let rotated = wholeRotatedSize(for: pixelSize)
        let crop = resolvedCropRect(for: pixelSize)
        return CGPoint(
            x: fitted.minX + (unit.x * rotated.width - crop.minX) / crop.width * fitted.width,
            y: fitted.minY + (unit.y * rotated.height - crop.minY) / crop.height * fitted.height
        )
    }

    /// A line `points` wide on the preview drawn in `fitted`, as a share of the rotated picture's shorter side.
    func strokeWidthFraction(_ points: CGFloat, fitted: CGRect, pixelSize: CGSize) -> CGFloat {
        let rotated = wholeRotatedSize(for: pixelSize)
        guard fitted.width > 0 else { return 0 }
        let pixels = points * resolvedCropRect(for: pixelSize).width / fitted.width
        return pixels / min(rotated.width, rotated.height)
    }

    /// The on-screen width over `fitted` of a line whose width is `fraction` of the rotated picture's shorter side.
    func viewLineWidth(_ fraction: CGFloat, fitted: CGRect, pixelSize: CGSize) -> CGFloat {
        let rotated = wholeRotatedSize(for: pixelSize)
        return fraction * min(rotated.width, rotated.height) * fitted.width / resolvedCropRect(for: pixelSize).width
    }

    /// The rotated picture in whole pixels, never empty (the size `resolvedCropRect` resolves inside).
    private func wholeRotatedSize(for pixelSize: CGSize) -> CGSize {
        let size = rotatedSize(for: pixelSize)
        return CGSize(width: max(size.width.rounded(), 1), height: max(size.height.rounded(), 1))
    }
}
